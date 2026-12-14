// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// One of several models the server keeps loaded, in the model list: tap
/// to make it the one that answers, or unload it on its own.
struct LoadedModelRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let loaded: LoadedModel
    let subtitle: String
    var onChoose: () -> Void
    var onUnload: () -> Void

    var body: some View {
        let chat = app.chat
        let title = chat.title(of: loaded)
        let isActive = chat.cloudModel == nil && chat.answeringLoadedModel?.isSame(as: loaded) == true
        // The button goes under the name at the largest text sizes.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            if isActive {
                // Not a disabled button, so its context usage can be tapped.
                choice(title: title, isActive: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isSelected)
            } else {
                Button(action: onChoose) {
                    choice(title: title, isActive: false)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Answers from now on")
            }

            Button("Unload", action: onUnload)
                .font(.subheadline.weight(.medium))
                .buttonStyle(.bordered)
                .tint(Theme.mutedForeground)
                // The quantization tells two of one repository apart.
                .accessibilityLabel("Unload " + ([title] + [loaded.quant].compactMap { $0 }).joined(separator: ", "))
        }
    }

    private func choice(title: String, isActive: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isActive ? Theme.primary : Theme.mutedForeground)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(isActive ? .medium : .regular))
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Theme.mutedForeground)
                if isActive, let usage = app.chat.openChatContextUsage {
                    ContextUsageLabel(used: usage.used, window: usage.window)
                }
            }
            Spacer(minLength: 8)
        }
        .contentShape(Rectangle())
    }
}
