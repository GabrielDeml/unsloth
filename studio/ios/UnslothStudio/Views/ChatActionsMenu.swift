// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The open chat's actions in the top bar: share, pin, fork, compact and jump
/// to a message. Keeps its place while no saved chat is open, so the bar does
/// not shift.
struct ChatActionsMenu: View {
    @Environment(AppModel.self) private var app
    /// Scrolls the transcript to the message with this ID.
    let onJump: (String) -> Void

    @State private var showJump = false

    private var chat: ChatStore { app.chat }

    var body: some View {
        if let thread = chat.currentThread {
            let pinned = chat.isPinned(thread)
            Menu {
                ShareLink(
                    item: ChatShareItem { [chat] in try await chat.markdown(for: thread) },
                    preview: SharePreview(thread.title)
                ) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Button {
                    chat.setPinned(thread, !pinned)
                } label: {
                    Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
                }
                .disabled(!chat.canPin(thread))
                if thread.pairID == nil {
                    Button {
                        Task { await chat.fork(thread) }
                    } label: {
                        Label("Fork", systemImage: "arrow.triangle.branch")
                    }
                    .disabled(!chat.canFork(thread))
                }
                if chat.offersCompaction(thread) {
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
                if MessageJumpSheet.messages(in: chat.messages).count > 3 {
                    Button {
                        showJump = true
                    } label: {
                        Label("Jump to a message", systemImage: "list.bullet")
                    }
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
        } else {
            Color.clear.frame(width: 44, height: 44)
        }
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
