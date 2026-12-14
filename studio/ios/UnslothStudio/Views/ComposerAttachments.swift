// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Each chat's composer attachments, so photos and documents stay with the
/// chat they were added in, as its unsent text does. Kept in memory only.
@MainActor
final class ComposerAttachmentsByChat {
    private var byChat: [String: ComposerAttachments] = [:]

    /// `nil` is a new chat.
    func attachments(for threadID: String?) -> ComposerAttachments {
        let key = threadID ?? ""
        if let existing = byChat[key] { return existing }
        let created = ComposerAttachments()
        byChat[key] = created
        return created
    }

    /// Edits have their own attachments, so cancelling one leaves the
    /// draft's as they were.
    private var edits: [String: ComposerAttachments] = [:]

    func attachments(editing message: ChatMessage) -> ComposerAttachments {
        if let existing = edits[message.id] { return existing }
        let created = ComposerAttachments(editing: message)
        edits[message.id] = created
        return created
    }

    /// Lets go of the attachments of edits that are over.
    func endEdits(except messageID: String?) {
        for (id, edit) in edits where id != messageID {
            edit.discardAll()
            edits[id] = nil
        }
    }
}

/// What the composer holds besides the text: images and documents waiting to
/// be sent, and the offer to attach a YouTube transcript. Files are read when
/// they are picked, so Send never waits on an upload.
@MainActor
@Observable
final class ComposerAttachments {
    private(set) var images: [PendingImage] = []
    private(set) var documents: [PendingDocument] = []
    /// Image batches still being read and downscaled; Send waits for them.
    private(set) var imageImports = 0
    private(set) var transcript: TranscriptState?
    /// YouTube links the user attached or dismissed, so they are not offered again.
    private(set) var settledLinks = Set<String>()

    enum TranscriptState: Equatable {
        case fetching(url: String)
        case failed(url: String, message: String)

        var url: String {
            switch self {
            case .fetching(let url), .failed(let url, _): return url
            }
        }
    }

    /// A sent message's own images and attachments while it is edited, kept
    /// as they were stored so they read the same in the web app.
    private(set) var kept: [KeptItem] = []

    enum KeptItem: Identifiable {
        /// An attachment record, written back unchanged.
        case attachment(MessageAttachment)
        /// An image inside the message's content, as compare and imported
        /// chats store them, at `index` among the message's parts.
        case image(index: Int, source: String)

        var id: String {
            switch self {
            case .attachment(let attachment): return attachment.id
            case .image(let index, _): return Self.partID(index)
            }
        }

        /// The picture to show, for an image the phone can display.
        var imageSource: String? {
            switch self {
            case .attachment(let attachment): return attachment.isImage ? attachment.dataURL : nil
            case .image(_, let source): return source
            }
        }

        static func partID(_ index: Int) -> String { "part-\(index)" }
    }

    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    init() {}

    init(editing message: ChatMessage) {
        kept = message.attachments.map(KeptItem.attachment) + message.parts.enumerated().compactMap { index, part in
            if case .image(let source) = part { return .image(index: index, source: source) }
            return nil
        }
        // Only links typed in the edit are offered: these went out with the
        // message, with their transcript or without it.
        while let link = YouTubeLink.first(in: message.text, excluding: settledLinks) {
            settledLinks.insert(link)
        }
    }

    var isEmpty: Bool { images.isEmpty && documents.isEmpty && kept.isEmpty }

    /// What an edit of `message` holds besides its text: the message's other
    /// parts less the images removed, and its attachments, kept then added.
    func edit(of message: ChatMessage) -> (parts: [MessagePart], attachments: [MessageAttachment]) {
        let keptIDs = Set(kept.map(\.id))
        let parts = message.parts.enumerated().compactMap { index, part -> MessagePart? in
            switch part {
            case .text: return nil
            case .image: return keptIDs.contains(KeptItem.partID(index)) ? part : nil
            default: return part
            }
        }
        let attachments = kept.compactMap { item -> MessageAttachment? in
            if case .attachment(let attachment) = item { return attachment }
            return nil
        }
        return (parts, attachments + images.map(\.attachment) + readyDocuments)
    }

    /// Nothing is still being read, and nothing failed that would be lost.
    var isReadyToSend: Bool {
        imageImports == 0 && documents.allSatisfy { $0.attachment != nil }
    }

    var readyDocuments: [MessageAttachment] { documents.compactMap(\.attachment) }

    /// Puts back what a queued message took, in front of anything added since.
    func restore(images: [PendingImage], documents: [PendingDocument]) {
        self.images = images + self.images
        self.documents = documents + self.documents
    }

    // MARK: Removing

    func remove(imageID: String) {
        images.removeAll { $0.id == imageID }
    }

    func remove(keptID: String) {
        kept.removeAll { $0.id == keptID }
    }

    func remove(documentID: String) {
        tasks.removeValue(forKey: documentID)?.cancel()
        tasks.removeValue(forKey: Self.originalKey(documentID))?.cancel()
        documents.removeAll { $0.id == documentID }
    }

    func discardImages() {
        for (key, task) in tasks where key.hasPrefix("images-") {
            task.cancel()
            tasks[key] = nil
        }
        imageImports = 0
        images = []
    }

    func discardAll() {
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        imageImports = 0
        images = []
        documents = []
        transcript = nil
    }

    private func run(_ key: String, _ work: @escaping @MainActor () async -> Void) {
        tasks[key] = Task { [weak self] in
            await work()
            if !Task.isCancelled { self?.tasks[key] = nil }
        }
    }

    // MARK: Images

    func addPhotos(_ items: [PhotosPickerItem], chat: ChatStore) {
        importImages(items.map { .photo($0) }, chat: chat)
    }

    func addImages(_ pictures: [UIImage], chat: ChatStore) {
        importImages(pictures.map { .picture($0) }, chat: chat)
    }

    private enum ImageSource {
        case photo(PhotosPickerItem)
        case file(URL)
        case picture(UIImage)
    }

    /// Every image source ends here: read one at a time, checked against the
    /// web app's size limit, and downscaled off the main thread.
    private func importImages(_ sources: [ImageSource], chat: ChatStore) {
        guard !sources.isEmpty else { return }
        imageImports += 1
        run("images-" + UUID().uuidString) { [weak self] in
            let limit = AttachmentLimits.imageBytes
            var loaded: [PendingImage] = []
            var tooLarge: [String] = []
            var failed = 0
            for source in sources {
                guard !Task.isCancelled else { return }
                var image: PendingImage?
                switch source {
                case .photo(let item):
                    guard let data = try? await item.loadTransferable(type: Data.self) else { break }
                    guard data.count <= limit else {
                        tooLarge.append("This photo")
                        continue
                    }
                    image = await Self.normalize { UIImage(data: data) }
                case .file(let url):
                    let name = url.lastPathComponent
                    switch await Self.read(url, limit: limit) {
                    case .tooLarge:
                        tooLarge.append(name)
                        continue
                    case .failed:
                        break
                    case .data(let data):
                        image = await Self.normalize { UIImage(data: data) }
                        image?.name = (name as NSString).deletingPathExtension + ".jpg"
                    }
                case .picture(let picture):
                    image = await Self.normalize { picture }
                }
                if let image { loaded.append(image) } else { failed += 1 }
            }
            guard let self, !Task.isCancelled else { return }
            self.imageImports = max(0, self.imageImports - 1)
            self.images += loaded
            let megabytes = AttachmentLimits.megabytes(limit)
            if tooLarge.count == 1 {
                chat.banner = "\(tooLarge[0]) is over the \(megabytes) MB image limit."
            } else if tooLarge.count > 1 {
                chat.banner = "\(tooLarge.count) images are over the \(megabytes) MB image limit."
            } else if failed > 0 {
                chat.banner = failed == 1 ? "One image couldn't be added." : "\(failed) images couldn't be added."
            }
        }
    }

    private nonisolated static func normalize(_ decode: @escaping @Sendable () -> UIImage?) async -> PendingImage? {
        await Task.detached(priority: .userInitiated) {
            decode().flatMap { PendingImage(image: $0) }
        }.value
    }

    // MARK: Files

    /// Files picked in the Files app: pictures join the images, audio
    /// becomes a clip, a video is sent as it is, everything else is read
    /// as a document.
    func addFiles(_ urls: [URL], chat: ChatStore) {
        var pictures: [ImageSource] = []
        for url in urls {
            let name = url.lastPathComponent
            if VideoClip.isVideo(name) {
                addVideoFile(url, chat: chat)
                continue
            }
            if AudioClip.isAudio(name) {
                addAudioFile(url, chat: chat)
                continue
            }
            guard DocumentText.isPicture(name) else {
                addDocument(url, chat: chat)
                continue
            }
            if chat.canAttachImages {
                pictures.append(.file(url))
            } else {
                chat.banner = "The selected model can't read images, so \(name) wasn't attached."
            }
        }
        importImages(pictures, chat: chat)
    }

    /// Images and files dropped from another app, added as if chosen in the
    /// Files app. Returns false when there is nothing to add.
    func addDropped(_ providers: [NSItemProvider], chat: ChatStore) -> Bool {
        let items = providers.compactMap { provider in
            Self.droppedType(provider).map { (provider, $0, provider.suggestedName) }
        }
        guard !items.isEmpty else { return false }
        // The system hands out a drop's data only while the drop is being
        // delivered, so every copy is asked for before this returns.
        let copies = items.map { Self.copyDropped($0.0, type: $0.1, name: $0.2) }
        // Counted as an import while copied, so the strip shows it and Send waits.
        imageImports += 1
        run("drop-" + UUID().uuidString) { [weak self] in
            var urls: [URL] = []
            for copy in copies {
                for await url in copy {
                    if let url { urls.append(url) }
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.imageImports = max(0, self.imageImports - 1)
            let failed = items.count - urls.count
            if failed > 0 {
                chat.banner = failed == 1 ? "One dropped item couldn't be added." : "\(failed) dropped items couldn't be added."
            }
            self.addFiles(urls, chat: chat)
        }
        return true
    }

    /// What to read from a dropped item: an image, else a file's own type.
    /// Text and links dragged out of a page are not files.
    private static func droppedType(_ provider: NSItemProvider) -> UTType? {
        let types = provider.registeredContentTypes
        if let image = types.first(where: { $0.conforms(to: .image) }) { return image }
        guard provider.suggestedName != nil,
              !types.contains(where: { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) }) else { return nil }
        return types.first { $0.conforms(to: .data) }
    }

    /// Starts copying a dropped item to a file of its own, since the one the
    /// system hands over is deleted once read. The stream gives the copy, or
    /// nil if it failed.
    private nonisolated static func copyDropped(_ provider: NSItemProvider, type: UTType, name: String?) -> AsyncStream<URL?> {
        AsyncStream { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                defer { continuation.finish() }
                guard let url else {
                    continuation.yield(nil)
                    return
                }
                var fileName = (name ?? url.deletingPathExtension().lastPathComponent)
                    .replacingOccurrences(of: "/", with: "-")
                let ext = url.pathExtension.isEmpty ? type.preferredFilenameExtension ?? "" : url.pathExtension
                if !ext.isEmpty, (fileName as NSString).pathExtension.lowercased() != ext.lowercased() {
                    fileName += "." + ext
                }
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Dropped", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                let copy = folder.appendingPathComponent(fileName)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.yield(copy)
                } catch {
                    continuation.yield(nil)
                }
            }
        }
    }

    private func addDocument(_ url: URL, chat: ChatStore) {
        let name = url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        let plainText = DocumentText.isPlainText(type)
        // Checked before reading, so a file the server would turn away is
        // not read and uploaded first.
        guard plainText || DocumentText.serverReads(name) else {
            chat.banner = "\(name) wasn't attached. This type of file can't be read."
            return
        }
        let limit = plainText ? AttachmentLimits.textBytes : AttachmentLimits.documentBytes
        let contentType = type.preferredMIMEType ?? "application/octet-stream"
        let document = PendingDocument(name: name, contentType: contentType)
        documents.append(document)
        let form = ChatStore.FileUploadForm(fileName: name, contentType: contentType)

        run(document.id) { [weak self] in
            let outcome: ReadOutcome
            switch await Self.read(url, limit: limit, form: form) {
            case .tooLarge:
                let kind = plainText ? "text files" : "documents"
                outcome = ReadOutcome(
                    state: .failed("Too large"),
                    notice: "\(name) is over the \(AttachmentLimits.megabytes(limit)) MB limit for \(kind)."
                )
            case .failed:
                outcome = ReadOutcome(state: .failed("Couldn't open"), notice: "Couldn't open \(name).")
            case .data(let body):
                if chat.keepsOriginal(name: name, bytes: body.count - form.head.count - form.tail.count) {
                    self?.storeOriginal(body, form: form, of: document.id, chat: chat)
                }
                outcome = await Self.documentText(body, form: form, name: name, type: type, plainText: plainText, chat: chat)
            }
            // A document removed or discarded meanwhile leaves no trace.
            guard let self, !Task.isCancelled,
                  let index = self.documents.firstIndex(where: { $0.id == document.id }) else { return }
            self.documents[index].state = outcome.state
            if let error = outcome.error {
                chat.report(error, prefix: "Couldn't read \(name). ")
            } else if let notice = outcome.notice {
                chat.banner = notice
            }
        }
    }

    private struct ReadOutcome {
        var state: PendingDocument.State
        /// Shown in the banner: a limit that was hit, or a server warning.
        var notice: String?
        /// Reported through the store, which also catches a lost session.
        var error: Error?
    }

    /// Reads a document's text the way the web app does: plain text on the
    /// device, everything else on the server, with PDFKit standing in for a
    /// server that cannot read PDFs. `body` is the file inside `form`.
    private static func documentText(
        _ body: Data, form: ChatStore.FileUploadForm, name: String, type: UTType, plainText: Bool, chat: ChatStore
    ) async -> ReadOutcome {
        let empty = ReadOutcome(state: .failed("No text"), notice: "\(name) has no text to read.")
        let data = form.file(in: body)
        if plainText, let text = await decodeText(data) {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return empty }
            return ReadOutcome(state: .ready(DocumentText.stored(name: name, text: text)))
        }
        var extracted: ChatStore.ExtractedText?
        var sessionError: Error?
        do {
            extracted = try await chat.extractText(body, form: form)
        } catch is CancellationError {
            return ReadOutcome(state: .failed("Cancelled"))
        } catch {
            guard type.conforms(to: .pdf), let local = await pdfText(data) else {
                return ReadOutcome(state: .failed("Couldn't read"), error: error)
            }
            extracted = local
            // Read on the device, but a lost session still needs signing in again.
            if ChatStore.isSessionError(error) { sessionError = error }
        }
        guard let extracted, !extracted.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return empty
        }
        var notice: String?
        if let warning = extracted.warning, !warning.isEmpty {
            notice = warning
        } else if extracted.truncated {
            notice = "\(name) is long, so only its first \(AttachmentLimits.megabytes(AttachmentLimits.textBytes)) MB of text is attached."
        }
        let text = extracted.truncated ? extracted.text + DocumentText.truncationNote : extracted.text
        return ReadOutcome(state: .ready(DocumentText.stored(name: name, text: text)), notice: notice, error: sessionError)
    }

    private nonisolated static func decodeText(_ data: Data) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard var text = String(data: data, encoding: .utf8) else { return nil }
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            return text
        }.value
    }

    /// On-device PDF text, capped like the server's.
    private nonisolated static func pdfText(_ data: Data) async -> ChatStore.ExtractedText? {
        await Task.detached(priority: .userInitiated) {
            guard let text = PDFDocument(data: data)?.string,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let limit = AttachmentLimits.textBytes
            guard text.utf8.count > limit else { return ChatStore.ExtractedText(text: text, truncated: false) }
            let clipped = String(decoding: text.utf8.prefix(limit), as: UTF8.self)
            return ChatStore.ExtractedText(text: clipped, truncated: true)
        }.value
    }

    private enum FileRead {
        /// The file, between the form's head and tail when read with one.
        case data(Data)
        case tooLarge
        case failed
    }

    /// Reads a picked file, downloading it first if it is in iCloud. With a
    /// form, the file is read straight into the form's body, so a large
    /// document is held in memory once rather than copied into an upload.
    private nonisolated static func read(_ url: URL, limit: Int, form: ChatStore.FileUploadForm? = nil) async -> FileRead {
        await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var result = FileRead.failed
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
                let size = (try? readable.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size <= limit else {
                    result = .tooLarge
                    return
                }
                guard let handle = try? FileHandle(forReadingFrom: readable) else { return }
                defer { try? handle.close() }
                let head = form?.head ?? Data()
                let tail = form?.tail ?? Data()
                var data = Data(capacity: head.count + size + tail.count)
                data.append(head)
                do {
                    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                        data.append(chunk)
                        guard data.count - head.count <= limit else {
                            result = .tooLarge
                            return
                        }
                    }
                } catch {
                    return
                }
                data.append(tail)
                result = .data(data)
            }
            return result
        }.value
    }

    // MARK: Audio clips

    /// The audio clips in the composer, an edited message's own included.
    var audioClips: [MessageAttachment] {
        let keptClips = kept.compactMap { item -> MessageAttachment? in
            guard case .attachment(let attachment) = item, attachment.audioClipData != nil else { return nil }
            return attachment
        }
        return keptClips + documents.compactMap { document -> MessageAttachment? in
            guard case .audio(let clip) = document.state else { return nil }
            return clip
        }
    }

    /// Adds a recording or an audio file as a clip. Returns why it was
    /// refused, if it was.
    @discardableResult
    func addAudio(_ data: Data, name: String, contentType: String, chat: ChatStore) -> String? {
        if let refusal = clipRefusal(bytes: data.count, chat: chat) { return refusal }
        var document = PendingDocument(name: name, contentType: contentType)
        document.state = .audio(AudioClip.attachment(id: document.id, name: name, contentType: contentType, data: data))
        documents.append(document)
        return nil
    }

    private func clipRefusal(bytes: Int, chat: ChatStore) -> String? {
        guard chat.canAttachAudio else { return "The selected model can't take audio." }
        return chat.audioAddError(attached: audioClips, bytes: bytes)
    }

    /// An audio file is sent as it is, as the web app sends one; the server
    /// reads its format.
    private func addAudioFile(_ url: URL, chat: ChatStore) {
        let name = url.lastPathComponent
        guard chat.canAttachAudio else {
            chat.banner = "The selected model can't take audio, so \(name) wasn't attached."
            return
        }
        let contentType = AudioClip.contentType(of: name)
        // Shown as being read, so Send waits for it.
        let reading = PendingDocument(name: name, contentType: contentType)
        documents.append(reading)
        run(reading.id) { [weak self] in
            let read = await Self.read(url, limit: AudioClip.maxBytes)
            guard let self, !Task.isCancelled,
                  let index = self.documents.firstIndex(where: { $0.id == reading.id }) else { return }
            var refusal: String?
            switch read {
            case .tooLarge:
                refusal = "\(name) wasn't attached. Audio size exceeds the \(AudioClip.maxBytesLabel) limit."
            case .failed:
                refusal = "Couldn't open \(name)."
            case .data(let data) where data.isEmpty:
                refusal = "\(name) has no audio."
            case .data(let data):
                if let reason = self.clipRefusal(bytes: data.count, chat: chat) {
                    refusal = "\(name) wasn't attached. \(reason)"
                } else {
                    self.documents[index].state = .audio(
                        AudioClip.attachment(id: reading.id, name: name, contentType: contentType, data: data)
                    )
                }
            }
            if let refusal {
                self.documents.remove(at: index)
                chat.banner = refusal
            }
        }
    }

    // MARK: Videos

    /// Videos being read or ready, by document id.
    @ObservationIgnored private var videoIDs = Set<String>()

    /// One video per message, as in the web app: an edited message's own
    /// counts, and so does one still being read.
    var hasVideo: Bool {
        kept.contains { item in
            if case .attachment(let attachment) = item { return attachment.videoClipData != nil }
            return false
        } || documents.contains { document in
            // A queued message's video put back is counted by its state.
            if case .video = document.state { return true }
            return videoIDs.contains(document.id)
        }
    }

    /// A video from the photo library.
    func addVideo(_ item: PhotosPickerItem, chat: ChatStore) {
        importVideo(name: "Video", ownsFile: true, chat: chat) {
            (try? await item.loadTransferable(type: PickedVideo.self))?.url
        }
    }

    private func addVideoFile(_ url: URL, chat: ChatStore) {
        importVideo(name: url.lastPathComponent, ownsFile: false, chat: chat) { url }
    }

    /// A video is sent as it is, as the web app sends one; the server reads
    /// its container. `ownsFile`: the file is the app's own copy, removed
    /// once read.
    private func importVideo(
        name: String, ownsFile: Bool, chat: ChatStore, file: @escaping @MainActor () async -> URL?
    ) {
        guard chat.canAttachVideo else {
            chat.banner = "The selected model can't read video, so \(name) wasn't attached."
            return
        }
        guard !hasVideo else {
            chat.banner = "Only one video can be attached per message."
            return
        }
        // Shown as being read, so Send waits for it.
        let reading = PendingDocument(name: name, contentType: VideoClip.contentType(of: name))
        documents.append(reading)
        videoIDs.insert(reading.id)
        run(reading.id) { [weak self] in
            let url = await file()
            var read = VideoRead.failed
            if let url { read = await Self.readBase64(url, limit: VideoClip.maxBytes) }
            if ownsFile, let url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            guard let self, !Task.isCancelled,
                  let index = self.documents.firstIndex(where: { $0.id == reading.id }) else { return }
            let name = url?.lastPathComponent ?? name
            var refusal: String?
            switch read {
            case .tooLarge:
                refusal = "\(name) wasn't attached. Videos from the phone can be up to \(VideoClip.maxBytesLabel): "
                    + "a larger one doesn't fit in the phone's memory while it is sent. "
                    + "Trim it, or attach it in Full Studio, which takes up to \(VideoClip.serverMaxBytesLabel)."
            case .failed:
                refusal = url == nil ? "Couldn't add that video." : "Couldn't open \(name)."
            case .empty:
                refusal = "\(name) has no video."
            case .base64(let base64):
                let contentType = VideoClip.contentType(of: name)
                self.documents[index].name = name
                self.documents[index].contentType = contentType
                self.documents[index].state = .video(
                    VideoClip.attachment(id: reading.id, name: name, contentType: contentType, base64: base64)
                )
            }
            if let refusal {
                self.documents.remove(at: index)
                chat.banner = refusal
            }
        }
    }

    private enum VideoRead {
        case base64(String)
        case tooLarge
        case empty
        case failed
    }

    /// Reads a video as base64 a few megabytes at a time, so the file and
    /// its base64 are never in memory together. Its size is checked first.
    private nonisolated static func readBase64(_ url: URL, limit: Int) async -> VideoRead {
        await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var result = VideoRead.failed
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
                let size = (try? readable.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size <= limit else {
                    result = .tooLarge
                    return
                }
                guard let handle = try? FileHandle(forReadingFrom: readable) else { return }
                defer { try? handle.close() }
                var base64 = ""
                base64.reserveCapacity((size + 2) / 3 * 4)
                // Bytes past the last whole group of three, encoded with the next chunk.
                var pending = Data()
                var total = 0
                do {
                    while let chunk = try handle.read(upToCount: 3 << 20), !chunk.isEmpty {
                        total += chunk.count
                        guard total <= limit else {
                            result = .tooLarge
                            return
                        }
                        pending.append(chunk)
                        let whole = pending.count - pending.count % 3
                        base64 += pending.prefix(whole).base64EncodedString()
                        pending.removeFirst(whole)
                    }
                } catch {
                    return
                }
                base64 += pending.base64EncodedString()
                result = total == 0 ? .empty : .base64(base64)
            }
            return result
        }.value
    }

    // MARK: YouTube transcripts

    /// The link to offer a transcript for: the one being fetched or that
    /// failed, else the first video link in the draft not yet handled.
    func transcriptLink(in draft: String) -> String? {
        if let transcript { return transcript.url }
        return YouTubeLink.first(in: draft, excluding: settledLinks)
    }

    func attachTranscript(_ url: String, chat: ChatStore) {
        guard transcript == nil else { return }
        transcript = .fetching(url: url)
        run("transcript") { [weak self] in
            do {
                let result = try await chat.youTubeTranscript(url: url)
                let name = result.fileName
                guard let self, !Task.isCancelled else { return }
                let document = PendingDocument(
                    name: name, contentType: "text/plain",
                    state: .ready(DocumentText.stored(name: name, text: result.fileText))
                )
                self.documents.append(document)
                // A transcript is a text file to the code sandbox too,
                // while python runs in Studio.
                let file = Data(result.fileText.utf8)
                if chat.keepsOriginal(name: name, bytes: file.count) {
                    let form = ChatStore.FileUploadForm(fileName: name, contentType: "text/plain")
                    self.storeOriginal(form.head + file + form.tail, form: form, of: document.id, chat: chat)
                }
                self.settledLinks.insert(url)
                self.transcript = nil
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError) else { return }
                // A signed-out session goes to the app shell; anything else is
                // shown quietly in the offer itself.
                if ChatStore.isSessionError(error) { chat.report(error) }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.transcript = .failed(url: url, message: message)
            }
        }
    }

    // MARK: Original files

    private static func originalKey(_ documentID: String) -> String { documentID + "-original" }

    /// Stores the file itself for the code sandbox, apart from reading its
    /// text: the document is ready as soon as its text is, and a slow or
    /// failed upload never holds up sending.
    private func storeOriginal(_ body: Data, form: ChatStore.FileUploadForm, of documentID: String, chat: ChatStore) {
        run(Self.originalKey(documentID)) { [weak self] in
            let original = await chat.uploadOriginal(body, form: form)
            guard let self, !Task.isCancelled, let original,
                  let index = self.documents.firstIndex(where: { $0.id == documentID }) else { return }
            self.documents[index].original = original
            self.documents[index].originalStoredAt = Date()
        }
    }

    func dismissTranscript(_ url: String) {
        settledLinks.insert(url)
        if transcript?.url == url {
            tasks.removeValue(forKey: "transcript")?.cancel()
            transcript = nil
        }
    }
}

/// A video from the photo library, copied to a file of the app's own, since
/// the one the system hands over is deleted once the import returns.
private struct PickedVideo: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("Videos", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedVideo(url: copy)
        }
    }
}
