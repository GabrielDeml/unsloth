// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Marks a compare chat in the chat list and search results.
struct CompareChatMark: View {
    var body: some View {
        Image(systemName: "rectangle.split.2x1")
            .font(.caption)
            .foregroundStyle(Theme.mutedForeground)
            .accessibilityLabel("Compare chat")
    }
}

/// Under the top bar of an open compare chat: which side is on screen, and
/// a switch to read the other. Sending goes to the side on screen.
struct ComparePaneBar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let chat = app.chat
        if let panes = chat.openComparePanes, let current = chat.currentThreadID {
            HStack(spacing: 8) {
                CompareChatMark()
                Picker(
                    "Side",
                    selection: Binding(
                        get: { current },
                        set: { id in
                            guard let pane = panes.first(where: { $0.id == id }) else { return }
                            chat.open(pane)
                        }
                    )
                ) {
                    ForEach(panes) { pane in
                        Text(chat.comparePaneTitle(pane, in: panes)).tag(pane.id)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .frame(maxWidth: 760)
        }
    }
}
