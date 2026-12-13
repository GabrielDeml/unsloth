// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Stands in for the composer in a chat made with the web app's characters:
/// the web app writes those replies in character, so the chat continues there.
struct CharacterChatNotice: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var onOpenStudio: () -> Void

    var body: some View {
        // The button goes under the note at the largest text sizes.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Label {
                Text("Character chats continue in the web app.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "theatermasks")
                    .foregroundStyle(Theme.mutedForeground)
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button("Open in Full Studio", action: onOpenStudio)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(Theme.primary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.composer, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Theme.border.opacity(0.9), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
    }
}
