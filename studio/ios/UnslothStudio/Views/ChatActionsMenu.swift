// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The open chat's actions in the top bar: share, pin and fork. Keeps its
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
