// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import CryptoKit
import Foundation
import LlamaKit
import os
import UIKit

/// A GGUF model this app can download from Hugging Face and run with
/// llama.cpp. The revision is a commit, so the bytes never change.
struct LlamaModel: Identifiable, Equatable, Sendable {
    let name, repo, quant, file, revision, sha256: String
    let bytes: Int64

    /// The `repo:QUANT` syntax of llama.cpp's `-hf`, saved on chats.
    var modelID: String { "\(repo):\(quant)" }
    var id: String { OnDeviceModels.id(engine: OnDeviceModels.llamaEngine, model: modelID) }
    var url: URL { URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file)")! }
    /// The file, plus the 8K context, compute buffers and headroom.
    var memoryNeeded: Int64 { bytes + 1_000_000_000 }
    var size: String { bytes.formatted(.byteCount(style: .file)) }
}

/// The models offered, all Qwen3.5 with the same ChatML template and
/// thinking switch. Values from the Hugging Face API for each revision.
enum LlamaCatalog {
    static let models: [LlamaModel] = [
        LlamaModel(
            name: "Qwen3.5 0.8B", repo: "unsloth/Qwen3.5-0.8B-GGUF", quant: "Q4_K_M",
            file: "Qwen3.5-0.8B-Q4_K_M.gguf", revision: "6ab461498e2023f6e3c1baea90a8f0fe38ab64d0",
            sha256: "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517", bytes: 532_517_120
        ),
        LlamaModel(
            name: "Qwen3.5 2B", repo: "unsloth/Qwen3.5-2B-GGUF", quant: "Q4_K_M",
            file: "Qwen3.5-2B-Q4_K_M.gguf", revision: "f6d5376be1edb4d416d56da11e5397a961aca8ae",
            sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223", bytes: 1_280_835_840
        ),
        LlamaModel(
            name: "Qwen3.5 4B", repo: "unsloth/Qwen3.5-4B-GGUF", quant: "Q4_K_M",
            file: "Qwen3.5-4B-Q4_K_M.gguf", revision: "e87f176479d0855a907a41277aca2f8ee7a09523",
            sha256: "00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4", bytes: 2_740_937_888
        ),
    ]

    /// The model a saved id names, matched exactly.
    static func model(id: String) -> LlamaModel? {
        models.first { $0.id == id }
    }

    /// Memory this app may still use. The Simulator has no such limit, so
    /// half the Mac's memory stands in for it.
    static func availableMemory() -> Int64 {
        #if DEBUG
        // Debug builds only: `-debug.onDeviceMemoryMB <n>` tries a smaller device.
        let forced = UserDefaults.standard.integer(forKey: "debug.onDeviceMemoryMB")
        if forced > 0 { return Int64(forced) * 1_000_000 }
        #endif
        #if targetEnvironment(simulator)
        return Int64(ProcessInfo.processInfo.physicalMemory / 2)
        #else
        return Int64(os_proc_available_memory())
        #endif
    }
}

/// The catalog's models on this device: which are downloaded, downloading
/// or being checked. A model is downloaded when its file is in place, so
/// no index is kept. One download runs at a time, in a background session
/// that carries on while the app is suspended.
@MainActor
@Observable
final class OnDeviceLibrary {
    static let shared = OnDeviceLibrary()
    nonisolated static let sessionID = (Bundle.main.bundleIdentifier ?? "app") + ".models"

    enum State: Equatable {
        case notDownloaded
        /// The fraction received, `nil` before the first byte.
        case downloading(Double?)
        case checking
        case downloaded
        case failed(String)
    }

    private(set) var states: [String: State] = [:]
    /// What this device lets the app use, read once at launch before any
    /// model takes memory.
    let memoryBudget: Int64
    /// The system's handler from a launch for this session's events.
    @ObservationIgnored var backgroundEventsDone: (() -> Void)?
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    static let downloadFailed = "Couldn't download. Check your connection and tap to try again."
    static let damaged = "The download was damaged. Tap to try again."

    private init() {
        memoryBudget = LlamaCatalog.availableMemory()
        guard Llama.isAvailable else { return }
        let files = FileManager.default
        for model in LlamaCatalog.models {
            states[model.id] = files.fileExists(atPath: Self.fileURL(model).path(percentEncoded: false))
                ? .downloaded : .notDownloaded
        }
        // A download that finished while the app was not running to check it.
        for model in LlamaCatalog.models where states[model.id] == .notDownloaded
            && files.fileExists(atPath: Self.partialURL(model).path(percentEncoded: false)) {
            verify(model)
        }

        // The system hands a background session's events only to one made
        // with the same identifier, once per process.
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        // Nothing of the Studio server's session: no cookies, cache or credentials.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: ModelDownloadDelegate(), delegateQueue: nil)
        self.session = session
        session.getAllTasks { [weak self] found in
            let downloads = found.compactMap { $0 as? URLSessionDownloadTask }.filter { $0.state == .running }
            Task { @MainActor in self?.restore(downloads) }
        }

        LlamaOnDeviceEngine.setInBackground(UIApplication.shared.applicationState == .background)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                LlamaOnDeviceEngine.setInBackground(true)
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
                LlamaOnDeviceEngine.setInBackground(false)
            },
            center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
                LlamaOnDeviceEngine.memoryWarning()
            },
        ]
    }

    // MARK: Reading

    func state(_ model: LlamaModel) -> State { states[model.id] ?? .notDownloaded }

    func isDownloaded(_ model: LlamaModel) -> Bool { state(model) == .downloaded }

    /// The model, its context and some headroom fit in what this device allows.
    func fits(_ model: LlamaModel) -> Bool { model.memoryNeeded <= memoryBudget }

    /// A download is running or being checked; another waits for it.
    var isDownloading: Bool {
        states.values.contains {
            switch $0 {
            case .downloading, .checking: return true
            default: return false
            }
        }
    }

    /// Application Support, not Caches: iOS may clear Caches when space runs
    /// low, and these take minutes to download again.
    nonisolated static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory)
    }

    nonisolated static func fileURL(_ model: LlamaModel) -> URL {
        folder.appending(path: model.file, directoryHint: .notDirectory)
    }

    /// Where a download waits while it is checked.
    nonisolated static func partialURL(_ model: LlamaModel) -> URL {
        folder.appending(path: model.file + ".download", directoryHint: .notDirectory)
    }

    // MARK: Changing

    func download(_ model: LlamaModel) {
        guard let session, !isDownloading, !isDownloaded(model) else { return }
        let needed = model.bytes + 500_000_000
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        if let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < needed {
            states[model.id] = .failed(
                "Not enough free space: \(model.name) needs \(model.size). Free up space and tap to try again."
            )
            return
        }
        // A plain request: no Authorization header, since the files are public.
        let task = session.downloadTask(with: URLRequest(url: model.url))
        task.taskDescription = model.id
        task.countOfBytesClientExpectsToReceive = model.bytes
        tasks[model.id] = task
        states[model.id] = .downloading(nil)
        task.resume()
    }

    func cancelDownload(_ model: LlamaModel) {
        if let task = tasks.removeValue(forKey: model.id) {
            task.cancel()
        } else {
            // A task restored after a relaunch may not be known here yet.
            session?.getAllTasks { found in
                for task in found where task.taskDescription == model.id { task.cancel() }
            }
        }
        try? FileManager.default.removeItem(at: Self.partialURL(model))
        states[model.id] = .notDownloaded
    }

    /// A reply being written with the model runs to its end: the file it has
    /// mapped stays readable until then. A chat that still has the model
    /// chosen says so when a message is sent.
    func delete(_ model: LlamaModel) {
        guard isDownloaded(model) else { return }
        let url = Self.fileURL(model)
        try? FileManager.default.removeItem(at: url)
        guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        states[model.id] = .notDownloaded
        Task { await LlamaOnDeviceEngine.unload(file: url) }
    }

    // MARK: From the download session

    /// Whether a callback is about the task in use for the model. One about
    /// a task cancelled before a new one started is not.
    private func isCurrent(_ id: String, task: Int) -> Bool {
        tasks[id].map { $0.taskIdentifier == task } ?? true
    }

    fileprivate func progressed(_ id: String, task: Int, fraction: Double) {
        guard tasks[id]?.taskIdentifier == task else { return }
        states[id] = .downloading(fraction)
    }

    fileprivate func received(_ id: String, task: Int, moved: Bool) {
        guard isCurrent(id, task: task), let model = LlamaCatalog.model(id: id) else { return }
        tasks[id] = nil
        if moved {
            verify(model)
        } else {
            states[id] = .failed(Self.downloadFailed)
        }
    }

    fileprivate func failed(_ id: String, task: Int, cancelled: Bool) {
        guard isCurrent(id, task: task) else { return }
        tasks[id] = nil
        states[id] = cancelled ? .notDownloaded : .failed(Self.downloadFailed)
    }

    private func restore(_ found: [URLSessionDownloadTask]) {
        for task in found {
            guard let id = task.taskDescription, let model = LlamaCatalog.model(id: id), tasks[id] == nil else { continue }
            tasks[id] = task
            let received = task.countOfBytesReceived
            states[id] = .downloading(received > 0 ? min(1, Double(received) / Double(model.bytes)) : nil)
        }
    }

    // MARK: Checking

    /// The exact size, then the SHA-256 the catalog names, read in chunks
    /// off the main actor: the files are up to 2.7 GB.
    private func verify(_ model: LlamaModel) {
        states[model.id] = .checking
        let partial = Self.partialURL(model)
        let final = Self.fileURL(model)
        Task {
            let intact = await Task.detached(priority: .utility) { Self.isIntact(partial, model) }.value
            guard states[model.id] == .checking else { return }
            if intact, Self.place(partial, at: final) {
                states[model.id] = .downloaded
            } else {
                try? FileManager.default.removeItem(at: partial)
                states[model.id] = .failed(Self.damaged)
            }
        }
    }

    private nonisolated static func isIntact(_ url: URL, _ model: LlamaModel) -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) == model.bytes,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var hash = SHA256()
        do {
            // At the end of the file, read returns nil or nothing; a failed read throws.
            while try autoreleasepool(invoking: {
                guard let chunk = try handle.read(upToCount: 16 << 20), !chunk.isEmpty else { return false }
                hash.update(data: chunk)
                return true
            }) {}
        } catch {
            return false
        }
        let hex = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return hex == model.sha256
    }

    /// Moves a checked file into place, kept out of backups.
    private nonisolated static func place(_ partial: URL, at final: URL) -> Bool {
        let files = FileManager.default
        try? files.removeItem(at: final)
        guard (try? files.moveItem(at: partial, to: final)) != nil else { return false }
        var url = final
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return true
    }

    /// Creates the folder, kept out of backups, if it is not there yet.
    fileprivate nonisolated static func makeFolder() {
        var url = folder
        guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

/// The background session's delegate. Its callbacks arrive on the
/// session's own queue; state changes hop to the main actor.
private final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    /// The last whole percent sent, by task, so the list redraws once per percent.
    private let percents = OSAllocatedUnfairLock(initialState: [Int: Int]())

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard let id = downloadTask.taskDescription, let model = LlamaCatalog.model(id: id) else { return }
        let task = downloadTask.taskIdentifier
        let fraction = min(1, Double(totalBytesWritten) / Double(model.bytes))
        let percent = Int(fraction * 100)
        let changed = percents.withLock { sent -> Bool in
            guard sent[task] != percent else { return false }
            sent[task] = percent
            return true
        }
        guard changed else { return }
        Task { @MainActor in OnDeviceLibrary.shared.progressed(id, task: task, fraction: fraction) }
    }

    /// The file at `location` is deleted when this returns, so it is moved now.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription, let model = LlamaCatalog.model(id: id) else { return }
        let task = downloadTask.taskIdentifier
        var moved = false
        if (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 {
            OnDeviceLibrary.makeFolder()
            let partial = OnDeviceLibrary.partialURL(model)
            try? FileManager.default.removeItem(at: partial)
            moved = (try? FileManager.default.moveItem(at: location, to: partial)) != nil
        }
        Task { @MainActor in OnDeviceLibrary.shared.received(id, task: task, moved: moved) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let identifier = task.taskIdentifier
        percents.withLock { $0[identifier] = nil }
        // A finished download was handled when its file arrived.
        guard let error, let id = task.taskDescription else { return }
        let cancelled = (error as? URLError)?.code == .cancelled
        Task { @MainActor in OnDeviceLibrary.shared.failed(id, task: identifier, cancelled: cancelled) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            let done = OnDeviceLibrary.shared.backgroundEventsDone
            OnDeviceLibrary.shared.backgroundEventsDone = nil
            done?()
        }
    }
}
