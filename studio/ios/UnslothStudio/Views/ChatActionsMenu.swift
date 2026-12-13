// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The open chat's actions in the top bar: share, pin, fork and compact. Keeps its
/// place while no saved chat is open, so the bar does not shift.
struct ChatActionsMenu: View {
    @Environment(AppModel.self) private var app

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
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Theme.iconForeground)
            .accessibilityLabel("Chat actions")
        } else {
            Color.clear.frame(width: 44, height: 44)
        }
    }
}
