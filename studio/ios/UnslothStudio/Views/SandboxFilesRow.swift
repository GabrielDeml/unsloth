// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import QuickLook
import SwiftUI

/// The files a tool call created, under its card. Tapping one downloads it
/// with the session's credentials and opens it in Quick Look, where it can
/// be shared or saved to Files.
struct SandboxFilesRow: View {
    let files: [SandboxFile]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(files.count == 1 ? "File created" : "Files created")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.mutedForeground)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(files) { file in
                        SandboxFileChip(file: file)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }
}

private struct SandboxFileChip: View {
    @Environment(AppModel.self) private var app
    let file: SandboxFile

    @State private var download: Task<Void, Never>?
    @State private var preview: URL?

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                if download != nil {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "doc")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.mutedForeground)
                }
                Text(file.path)
                    .font(.footnote.monospaced())
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 240, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                if let size = file.size {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .background(Theme.secondary, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(file.fileName)
        .accessibilityValue(download != nil ? "Downloading" : file.size.map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        } ?? "")
        .accessibilityHint("Opens the file, to view, share or save it")
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in
            if new == nil, let old { SandboxFileDownloads.discard(old) }
        }
        .onDisappear { download?.cancel() }
        .presentsOverChat(preview != nil)
    }

    private func open() {
        guard download == nil else { return }
        let chat = app.chat
        // The file is held in memory on its way to disk.
        if let size = file.size, size > SandboxFileDownloads.sizeLimit {
            chat.banner = SandboxFileDownloads.tooLarge(file)
            return
        }
        download = Task {
            defer { download = nil }
            preview = await SandboxFileDownloads.open(file, for: chat)
        }
    }
}

/// Downloaded sandbox files, kept in the temporary folder only while they
/// are open.
@MainActor
enum SandboxFileDownloads {
    private static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("SandboxFiles", isDirectory: true)
    private static var clearedLeftovers = false
    static let sizeLimit: Int64 = 200 * 1024 * 1024

    /// Fetches `file` into a folder of its own, under its own name, so
    /// Quick Look and the share sheet show that name.
    static func fetch(_ file: SandboxFile, api: APIClient) async throws -> URL {
        let route = ToolEnvelope.sandboxRoute(session: file.session, file: file.path)
        let data = try await api.data(route.path, query: route.query, timeout: 120)
        try Task.checkCancellation()
        // Files a previous run left open when the app was closed.
        if !clearedLeftovers {
            clearedLeftovers = true
            try? FileManager.default.removeItem(at: folder)
        }
        let target = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(file.fileName)
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: target, options: .atomic)
        }.value
        return target
    }

    /// Fetches `file` to open in Quick Look. Nil when it could not be
    /// fetched, which the chat's banner explains, or when cancelled.
    static func open(_ file: SandboxFile, for chat: ChatStore) async -> URL? {
        let session = chat.session
        do {
            // A link in a reply carries no size, so the server is asked.
            if file.size == nil {
                let route = ToolEnvelope.sandboxRoute(session: file.session, file: file.path)
                if let size = await chat.api.contentLength(route.path, query: route.query), size > sizeLimit {
                    guard !Task.isCancelled, chat.session == session else { return nil }
                    chat.banner = tooLarge(file)
                    return nil
                }
            }
            let url = try await fetch(file, api: chat.api)
            guard !Task.isCancelled, chat.session == session else {
                discard(url)
                return nil
            }
            return url
        } catch APIError.server(404, _) {
            guard chat.session == session else { return nil }
            chat.banner = "Couldn't find \(file.fileName) on the server."
        } catch {
            guard !Task.isCancelled, chat.session == session else { return nil }
            chat.report(error, prefix: "Couldn't open \(file.fileName). ")
        }
        return nil
    }

    static func tooLarge(_ file: SandboxFile) -> String {
        "\(file.fileName) is too large to open here. Download it from Full Studio."
    }

    static func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    /// Removes every downloaded file, including one whose preview was
    /// closed for it when the chat went away.
    static func discardAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}
