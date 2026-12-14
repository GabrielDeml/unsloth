// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Stands in for the composer while an archived chat is read: it can be
/// restored to the chat list to continue it.
struct ArchivedChatNotice: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let onRestore: () async -> Void

    @State private var restoring = false

    var body: some View {
        // The button goes under the note at the largest text sizes.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Label {
                Text("This chat is archived.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "archivebox")
                    .foregroundStyle(Theme.mutedForeground)
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button {
                restoring = true
                Task {
                    await onRestore()
                    restoring = false
                }
            } label: {
                if restoring {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Restore")
                }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(Theme.primary)
            .disabled(restoring)
            .accessibilityLabel("Restore")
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
