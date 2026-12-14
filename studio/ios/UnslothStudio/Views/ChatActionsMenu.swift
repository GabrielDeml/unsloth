// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The open chat's actions in the top bar, under the chat's title and
/// project: share, fork, compact and jump to a message, then what the chat
/// list's menu offers for it (pin, mark as unread, rename, move, sleep,
/// archive, delete). An archived chat being read offers Restore instead.
/// Keeps its place while no saved chat is open, so the bar does not shift.
struct ChatActionsMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openChatSettings) private var openChatSettings
    /// Scrolls the transcript to the message with this ID.
    let onJump: (String) -> Void
    /// Opens "Find in chat".
    let onFind: () -> Void

    @State private var showJump = false
    @State private var showFiles = false
    @State private var renaming: ChatRename?
    @State private var deleting: ChatDeletion?
    @State private var choosingSleepTime: SidebarRow?
    @State private var namingSection: SectionNaming?
    @State private var namingProject: ProjectNaming?
    /// The open chat's memory switch; `nil` hides it.
    @State private var memoryOn: Bool?

    private var chat: ChatStore { app.chat }

    var body: some View {
        // A container, so the dialogs stay put when a delete closes the chat.
        ZStack {
            if let thread = chat.currentThread {
                menu(for: thread)
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .chatRowDialogs(chat: chat, renaming: $renaming, deleting: $deleting, choosingSleepTime: $choosingSleepTime)
        .sectionDialogs(chat: chat, naming: $namingSection)
        .projectDialogs(chat: chat, naming: $namingProject, deleting: .constant(nil)) {}
        // Read again when a temporary chat is saved, which turns its memory on.
        .task(id: [chat.currentThread?.id, String(chat.accountMemoryChanges), String(chat.openChatIsTemporary)]) {
            memoryOn = nil
            guard let id = chat.currentThread?.id else { return }
            let state = await chat.chatMemory(id)
            if !Task.isCancelled { memoryOn = state }
        }
    }

    private func setMemory(_ on: Bool, for thread: ChatThread) {
        memoryOn = on
        Task {
            let state = await chat.setChatMemory(thread.id, on: on)
            if chat.currentThread?.id == thread.id { memoryOn = state }
        }
    }

    private func menu(for thread: ChatThread) -> some View {
        let pinned = chat.isPinned(thread)
        // Both panes of a compare chat, as its row in the chat list.
        // An archived chat being read is not in the list, so it is its own row.
        let panes = chat.threads.filter { $0.rowID == thread.rowID }
        let row = SidebarRow(panes: panes.isEmpty ? [thread] : panes)
        let replying = chat.replyingThreadIDs
        // A chat whose first message is still being saved is not on the
        // server yet, so a rename or archive of it would be refused.
        let onServer = !row.panes.contains { chat.unsyncedThreadIDs.contains($0.id) }
        // A temporary chat is deleted when it is left, so it offers only to
        // be kept, copied or deleted.
        let temporary = chat.isTemporary(thread)
        let archived = chat.openChatIsArchived
        let unread = chat.isUnread(row.panes)
        return Menu {
            Section {
                if !temporary {
                    ShareLink(
                        item: ChatShareItem { [chat] in try await chat.markdown(for: thread) },
                        preview: SharePreview(thread.title)
                    ) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    if thread.pairID == nil, !archived {
                        Button {
                            Task { await chat.fork(thread) }
                        } label: {
                            Label("Fork", systemImage: "arrow.triangle.branch")
                        }
                        .disabled(!chat.canFork(thread))
                    }
                } else {
                    Button {
                        Task { await chat.saveTemporaryChat(thread) }
                    } label: {
                        Label("Save chat to history", systemImage: "bookmark")
                    }
                    .disabled(chat.messages.isEmpty || replying.contains(thread.id))
                    Button {
                        Task {
                            guard let text = try? await chat.markdown(for: thread) else { return }
                            UIPasteboard.general.string = text
                            Haptics.success()
                        }
                    } label: {
                        Label("Copy as Markdown", systemImage: "doc.on.doc")
                    }
                    .disabled(chat.messages.isEmpty)
                }
                if chat.offersCompaction(thread), !archived {
                    Button {
                        guard chat.requestCompaction(of: thread) else { return }
                        let summarizes = chat.cloudModel != nil
                        // After the menu has closed: VoiceOver reads the
                        // button it returns to first and would cut this off.
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(700))
                            AccessibilityNotification.Announcement(
                                summarizes
                                    ? "Your next message will be sent with a summary of the older messages."
                                    : "Your next message will start a fresh context."
                            ).post()
                        }
                    } label: {
                        Label("Compact now", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                    .disabled(!chat.canCompact(thread))
                }
                if !chat.messages.isEmpty {
                    Button(action: onFind) {
                        Label("Find in chat", systemImage: "magnifyingglass")
                    }
                }
                if MessageJumpSheet.messages(in: chat.messages).count > 3 {
                    Button {
                        showJump = true
                    } label: {
                        Label("Jump to a message", systemImage: "list.bullet")
                    }
                }
                Button {
                    showFiles = true
                } label: {
                    Label("Files in this chat", systemImage: "folder")
                }
                if let openChatSettings, !archived {
                    Button {
                        openChatSettings()
                    } label: {
                        Label("Chat settings", systemImage: "gearshape")
                    }
                }
                if let memoryOn, !temporary, !archived {
                    Toggle(isOn: Binding(get: { memoryOn }, set: { setMemory($0, for: thread) })) {
                        Label("Memory", systemImage: "brain")
                    }
                    // The server keeps the switch only for a saved chat.
                    .disabled(!onServer)
                }
            } header: {
                Text(header(for: thread))
            }
            if archived {
                Button {
                    Task { await chat.restoreOpenArchivedChat() }
                } label: {
                    Label("Restore", systemImage: "tray.and.arrow.up")
                }
            } else if !temporary {
                Button {
                    chat.setPinned(thread, !pinned)
                } label: {
                    Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
                }
                .disabled(!chat.canPin(thread))
                Button {
                    chat.setUnread(row.panes, !unread)
                } label: {
                    if unread {
                        Label("Mark as read", systemImage: "eye")
                    } else {
                        Label("Mark as unread", systemImage: "eye.slash")
                    }
                }
                Button {
                    renaming = ChatRename(row)
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                .disabled(!onServer)
                ChatMoveMenu(
                    chat: chat, row: row,
                    onNewProject: { namingProject = ProjectNaming(moving: row.panes) },
                    onNewSection: { namingSection = SectionNaming(for: thread) }
                )
                ChatSleepItems(chat: chat, row: row, replying: row.panes.contains { replying.contains($0.id) }) {
                    choosingSleepTime = row
                }
                Divider()
                Button {
                    Task { await chat.archive(row.panes) }
                } label: {
                    Label("Archive", systemImage: "archivebox")
                }
                .disabled(!onServer)
            }
            Button(role: .destructive) {
                deleting = ChatDeletion(rows: [row])
            } label: {
                Label("Delete", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .foregroundStyle(Theme.iconForeground)
        .accessibilityLabel("Chat actions")
        .sheet(isPresented: $showJump) {
            MessageJumpSheet(onPick: onJump)
        }
        .presentsOverChat(showJump)
        .sheet(isPresented: $showFiles) {
            // A temporary chat has no folder menu in the web app.
            ChatFilesSheet(threadID: thread.id, canUpload: !archived && !temporary, onShow: onJump)
        }
        .presentsOverChat(showFiles)
    }

    /// The menu's title: the chat's, with its project on a second line.
    private func header(for thread: ChatThread) -> String {
        guard let project = chat.project(id: thread.projectID) else { return thread.title }
        return "\(thread.title)\n\(project.name)"
    }
}

/// The open chat's own messages, newest last, to scroll the transcript back to one.
struct MessageJumpSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let onPick: (String) -> Void

    static func messages(in messages: [ChatMessage]) -> [ChatMessage] {
        messages.filter { $0.role == .user && !$0.isHiddenRoleplayTurn }
    }

    var body: some View {
        let messages = Self.messages(in: app.chat.messages)
        NavigationStack {
            ScrollViewReader { proxy in
                List(messages) { message in
                    Button {
                        onPick(message.id)
                        dismiss()
                    } label: {
                        Text(Self.firstLine(of: message))
                            .font(.subheadline)
                            .foregroundStyle(Theme.foreground)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .onAppear {
                    if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .navigationTitle("Your messages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private static func firstLine(of message: ChatMessage) -> String {
        // Reads only up to the first line, however long the message is.
        let text = message.text.drop(while: \.isWhitespace)
        if !text.isEmpty {
            return String(text.prefix { !$0.isNewline }.prefix(200))
        }
        let images = message.imageSources.count
        if images > 0 { return images == 1 ? "Image" : "\(images) images" }
        return message.attachments.first?.name ?? "Message"
    }
}
