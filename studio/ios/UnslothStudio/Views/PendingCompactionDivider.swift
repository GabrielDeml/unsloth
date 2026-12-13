// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Below the last message while the chat waits to compact with the next
/// one, as the web app's dashed rule does. Cancel takes the request back.
struct PendingCompactionDivider: View {
    /// A cloud connection summarizes the older turns instead of starting a
    /// fresh context.
    let summarizes: Bool
    let onCancel: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                rule
                HStack(spacing: 6) {
                    title
                    Text("·").accessibilityHidden(true)
                    cancel
                }
                .fixedSize()
                rule
            }
            // Large text: stacked, so nothing is cut off.
            VStack(spacing: 2) {
                title.multilineTextAlignment(.center)
                cancel
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.mutedForeground)
        .frame(maxWidth: .infinity)
    }

    private var title: some View {
        Label(summarizes ? "Summarizes on the next message" : "Compacts on the next message", systemImage: "clock")
            .labelStyle(.titleAndIcon)
            .accessibilityLabel(
                summarizes
                    ? "Your next message will be sent with a summary of the older messages."
                    : "Your next message will start a fresh context."
            )
    }

    private var cancel: some View {
        Button("Cancel", action: onCancel)
            .buttonStyle(.plain)
            .foregroundStyle(Theme.link)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(summarizes ? "Cancel summary" : "Cancel compaction")
    }

    private var rule: some View {
        DashedRule()
            .stroke(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .frame(height: 1)
            .frame(maxWidth: .infinity)
    }
}

/// A horizontal line through the middle of its frame.
private struct DashedRule: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}
