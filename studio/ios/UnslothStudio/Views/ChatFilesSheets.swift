// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import QuickLook
import SwiftUI

/// The documents "This chat's documents" searches, as the web app's
/// documents bar shows them: add from Files, each file's indexing status,
/// and swipe to remove.
struct ThreadDocumentsSheet: View {
    let threadID: String

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var documents: [ProjectSource] = []
    @State private var loaded = false
    /// Why the list can't be shown.
    @State private var loadError: String?
    @State private var notice: String?
    /// The names of the files being added.
    @State private var adding: [String] = []
    /// Numbers list reads, so an older one that ends later is not shown.
    @State private var reads = 0
    @State private var picking = false

    private var chat: ChatStore { app.chat }
    private var indexing: Bool { documents.contains(where: \.isIndexing) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let loadError {
                        Text(loadError)
                            .font(.footnote)
                            .foregroundStyle(Theme.mutedForeground)
                    } else if !loaded {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        ForEach(documents) { document in
                            row(document)
                                .swipeActions {
                                    if document.linkedFolderID == nil {
                                        Button("Remove", role: .destructive) { remove(document) }
                                    }
                                }
                        }
                        ForEach(Array(adding.enumerated()), id: \.offset) { _, name in
                            row(name: name, status: "Uploading…", busy: true)
                        }
                        if documents.isEmpty && adding.isEmpty {
                            Text("Add documents, spreadsheets, slides, e-books, email, text, code, images or videos. Retrieval searches them when this chat needs them.")
                                .font(.footnote)
                                .foregroundStyle(Theme.mutedForeground)
                        }
                        Button {
                            notice = nil
                            picking = true
                        } label: {
                            Label("Add from Files", systemImage: "plus")
                        }
                    }
                } footer: {
                    if let notice {
                        Text(notice)
                            .foregroundStyle(Theme.destructive)
                    }
                }
            }
            .navigationTitle("Files for this chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): add(urls)
            case .failure: notice = "Couldn't open that file. Try choosing it again."
            }
        }
        .task { await load() }
        // While a file is being indexed, its status is read again.
        .task(id: indexing) {
            while indexing, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                await load()
            }
        }
    }

    private func row(_ document: ProjectSource) -> some View {
        let status: String? = if document.isIndexing {
            "Indexing…"
        } else if document.failed {
            "Couldn't index" + (document.error.map { ". \($0)" } ?? "")
        } else {
            nil
        }
        return row(name: document.filename, status: status, busy: document.isIndexing, failed: document.failed)
    }

    private func row(name: String, status: String?, busy: Bool, failed: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: failed ? "exclamationmark.triangle" : "doc")
                .foregroundStyle(failed ? Theme.destructive : Theme.iconForeground)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let status {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(failed ? Theme.destructive : Theme.mutedForeground)
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 0)
            if busy {
                ProgressView()
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        reads += 1
        let ticket = reads
        do {
            let read = try await chat.threadDocuments(threadID)
            guard ticket == reads else { return }
            documents = read
            loaded = true
        } catch is CancellationError {
        } catch APIError.server(404, _) where !loaded {
            loadError = "This server can't list a chat's documents."
        } catch {
            guard ticket == reads else { return }
            // A failed re-read keeps the list on screen.
            if !loaded { loadError = "Couldn't load the documents. \(error.localizedDescription)" }
        }
    }

    private func add(_ urls: [URL]) {
        let names = urls.map(\.lastPathComponent)
        adding += names
        Task {
            var failures: [String] = []
            for (url, name) in zip(urls, names) {
                do {
                    _ = try await chat.addThreadDocument(url, to: threadID)
                } catch {
                    failures.append("Couldn't add \(name). \(error.localizedDescription)")
                }
                // Listed by the server once it has it.
                await load()
                if let index = adding.firstIndex(of: name) { adding.remove(at: index) }
            }
            if !failures.isEmpty {
                notice = ([notice].compactMap { $0 } + failures).joined(separator: "\n")
            }
        }
    }

    /// Removed at once, and put back if the server refuses.
    private func remove(_ document: ProjectSource) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }) else { return }
        documents.remove(at: index)
        Task {
            do {
                try await chat.removeProjectSource(document.id)
            } catch {
                if !documents.contains(where: { $0.id == document.id }) {
                    documents.insert(document, at: min(index, documents.count))
                }
                notice = "Couldn't remove \(document.filename). \(error.localizedDescription)"
            }
            await load()
        }
    }
}

/// The files the open chat's tools wrote, as the web app's "Files in this
/// chat" lists them: grouped under the message that asked for them, newest
/// first, then the other files in the chat's folder. A file opens in Quick
/// Look; its menu shares it or scrolls the chat to the reply that wrote it.
/// Files can also be put in the folder for the tools without adding them
/// to the conversation.
struct ChatFilesSheet: View {
    let threadID: String
    let canUpload: Bool
    /// Scrolls the transcript to the message with this ID.
    let onShow: (String) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    /// The chat folders' listings; nil until read.
    @State private var folders: [SandboxFile]?
    @State private var query = ""
    @State private var download: Task<Void, Never>?
    /// Which file is downloading.
    @State private var opening: String?
    @State private var preview: URL?
    @State private var picking = false
    @State private var uploading = false
    @State private var uploadNotice: String?
    /// Shown here: the chat screen's banner is hidden behind this sheet.
    @State private var failures: [String] = []
    /// Files refused because their name is taken, offered to replace.
    @State private var taken: [URL] = []

    private var chat: ChatStore { app.chat }

    struct Item: Identifiable {
        var file: SandboxFile
        /// The reply whose tool call wrote it; nil for a file only the folder has.
        var messageID: String?
        var id: String { file.id }
    }

    struct FileGroup: Identifiable {
        /// The asking message's id; nil for the folder's other files.
        var promptID: String?
        var title: String
        var items: [Item]
        var id: String { promptID ?? "other:\(title)" }
    }

    var body: some View {
        let groups = shownGroups
        NavigationStack {
            List {
                if uploadNotice != nil || !failures.isEmpty {
                    Section {
                        if let uploadNotice {
                            Text(uploadNotice)
                                .font(.footnote)
                                .foregroundStyle(Theme.mutedForeground)
                        }
                        ForEach(failures, id: \.self) { failure in
                            Text(failure)
                                .font(.footnote)
                                .foregroundStyle(Theme.destructive)
                        }
                    }
                }
                if folders == nil, groups.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else if groups.isEmpty {
                    Text(query.isEmpty ? "No files yet. Files the chat's tools write show here." : "No matching files.")
                        .font(.footnote)
                        .foregroundStyle(Theme.mutedForeground)
                }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.items) { item in
                            row(item)
                        }
                    } header: {
                        Text(group.title)
                            .lineLimit(2)
                            .textCase(nil)
                    }
                }
            }
            .searchable(text: $query, prompt: "Search file names or prompts")
            .navigationTitle("Files in this chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if canUpload {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            picking = true
                        } label: {
                            if uploading {
                                ProgressView()
                            } else {
                                Label("Upload to chat folder", systemImage: "arrow.up.doc")
                            }
                        }
                        .disabled(uploading)
                    }
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): upload(urls, overwrite: false)
            case .failure: failures = ["Couldn't open that file. Try choosing it again."]
            }
        }
        .confirmationDialog(
            taken.count == 1 ? "\(taken[0].lastPathComponent) is already in the chat folder" : "\(taken.count) files are already in the chat folder",
            isPresented: Binding(get: { !taken.isEmpty }, set: { if !$0 { taken = [] } }),
            titleVisibility: .visible
        ) {
            Button("Replace", role: .destructive) {
                let urls = taken
                taken = []
                upload(urls, overwrite: true)
            }
            Button("Cancel", role: .cancel) { taken = [] }
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in
            if new == nil, let old { SandboxFileDownloads.discard(old) }
        }
        .task { await loadFolders() }
        .onDisappear { download?.cancel() }
    }

    // MARK: Rows

    private func row(_ item: Item) -> some View {
        let file = item.file
        let folder = (file.path as NSString).deletingLastPathComponent
        return HStack(spacing: 10) {
            Button { open(file) } label: {
                HStack(spacing: 10) {
                    if opening == file.id {
                        ProgressView()
                            .frame(width: 22)
                    } else {
                        Image(systemName: "doc")
                            .foregroundStyle(Theme.iconForeground)
                            .frame(width: 22)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.fileName)
                            .font(.subheadline)
                            .foregroundStyle(Theme.foreground)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !folder.isEmpty || file.size != nil {
                            Text([folder.isEmpty ? nil : folder + "/", file.size.map {
                                ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                            }].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(Theme.mutedForeground)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the file, to view, share or save it")
            Menu {
                Button { open(file) } label: {
                    Label("Open", systemImage: "eye")
                }
                ShareLink(item: SandboxShareFile(file: file, api: chat.api), preview: SharePreview(file.fileName)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                if let messageID = item.messageID, chat.messages.contains(where: { $0.id == messageID }) {
                    Button {
                        dismiss()
                        onShow(messageID)
                    } label: {
                        Label("Show in chat", systemImage: "text.bubble")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Theme.iconForeground)
            .accessibilityLabel("More for \(file.fileName)")
        }
    }

    private func open(_ file: SandboxFile) {
        guard download == nil else { return }
        let chat = self.chat
        failures = []
        // The file is held in memory on its way to disk.
        if let size = file.size, size > SandboxFileDownloads.sizeLimit {
            failures = [SandboxFileDownloads.tooLarge(file)]
            return
        }
        opening = file.id
        download = Task {
            defer {
                download = nil
                opening = nil
            }
            let url = await SandboxFileDownloads.open(file, for: chat)
            // Its failure went to the chat's banner, which this sheet covers.
            if url == nil, !Task.isCancelled, let shown = chat.banner {
                failures = [shown]
                chat.banner = nil
            }
            preview = url
        }
    }

    // MARK: Listing

    /// Files named by the chat's tool calls, under the message that asked
    /// for them; a file written again under a later message moves there.
    /// Then the folder's files no call named.
    private var groups: [FileGroup] {
        var entries: [(item: Item, prompt: ChatMessage?)] = []
        var prompt: ChatMessage?
        for message in chat.messages where !message.isStreaming && message.threadID == threadID {
            if message.role == .user {
                prompt = message
                continue
            }
            guard message.role == .assistant else { continue }
            for case .toolCall(let call) in message.parts {
                for file in call.createdFiles {
                    if let index = entries.firstIndex(where: { $0.item.id == file.id }) {
                        if entries[index].prompt?.id == prompt?.id {
                            entries[index].item.messageID = message.id
                            continue
                        }
                        entries.remove(at: index)
                    }
                    entries.append((Item(file: file, messageID: message.id), prompt))
                }
            }
        }
        let listed = folders ?? []
        var sizes: [String: Int64] = [:]
        for file in listed { sizes[file.id] = file.size }
        var result: [FileGroup] = []
        for entry in entries {
            var item = entry.item
            if let size = sizes[item.id] { item.file.size = size }
            if let last = result.indices.last, result[last].promptID == entry.prompt?.id {
                result[last].items.append(item)
            } else {
                result.append(FileGroup(promptID: entry.prompt?.id, title: entry.prompt.map(Self.title(of:)) ?? "Files", items: [item]))
            }
        }
        result.reverse()
        let named = Set(entries.map(\.item.id))
        let others = listed.filter { !named.contains($0.id) }.map { Item(file: $0, messageID: nil) }
        if !others.isEmpty {
            result.append(FileGroup(promptID: nil, title: "Other files", items: others))
        }
        return result
    }

    /// A group stays whole when its message matches; otherwise only the
    /// files whose names match are kept.
    private var shownGroups: [FileGroup] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return groups }
        return groups.compactMap { group in
            if group.promptID != nil, group.title.localizedStandardContains(query) { return group }
            let items = group.items.filter { $0.file.path.localizedStandardContains(query) }
            return items.isEmpty ? nil : FileGroup(promptID: group.promptID, title: group.title, items: items)
        }
    }

    private static func title(of message: ChatMessage) -> String {
        let text = message.text.drop(while: \.isWhitespace)
        if !text.isEmpty { return String(text.prefix { !$0.isNewline }.prefix(200)) }
        return message.attachments.first?.name ?? "Message"
    }

    private func loadFolders() async {
        var files: [SandboxFile] = []
        for session in chat.chatFolderSessions(of: threadID) {
            files += await chat.chatFolderFiles(session: session)
        }
        guard !Task.isCancelled else { return }
        folders = files
    }

    // MARK: Upload

    /// Puts the files in the chat's folder one by one, as the web app's
    /// "Upload to chat folder" does, then lists the folder again.
    private func upload(_ urls: [URL], overwrite: Bool) {
        uploading = true
        uploadNotice = nil
        failures = []
        let chat = self.chat
        Task {
            var added: [String] = []
            var refused: [URL] = []
            for url in urls {
                do {
                    switch try await chat.uploadToChatFolder(url, threadID: threadID, overwrite: overwrite) {
                    case .added(let name): added.append(name)
                    case .taken: refused.append(url)
                    }
                } catch {
                    failures.append("Couldn't upload \(url.lastPathComponent). \(error.localizedDescription)")
                }
            }
            if !added.isEmpty {
                let one = added.count == 1
                let what = one ? "Added \(added[0])" : "Added \(added.count) files"
                uploadNotice = "\(what) to the chat folder. Tools in this chat can open \(one ? "it" : "them") now. "
                    + (one ? "It is" : "They are") + " not added to the conversation."
                await loadFolders()
            }
            uploading = false
            taken = refused
        }
    }
}

/// A chat folder's file for the share sheet, downloaded only when a target
/// asks for it.
private struct SandboxShareFile: Transferable {
    let file: SandboxFile
    let api: APIClient

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            if let size = item.file.size, size > (await SandboxFileDownloads.sizeLimit) { throw CocoaError(.fileReadTooLarge) }
            return SentTransferredFile(try await SandboxFileDownloads.fetch(item.file, api: item.api))
        }
    }
}
