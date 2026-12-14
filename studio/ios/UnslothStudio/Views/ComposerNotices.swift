// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Says that the server holds tool calls back, while a tool that would run
/// there is on.
struct ToolCallsPausedRow: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "pause.circle")
                .accessibilityHidden(true)
            Text("Tool calls are paused while Global HTTPS is on, so web search and code tools will not run. "
                + "Allow tool calls in the server's settings.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(Theme.mutedForeground)
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
    }
}

/// The message queued to go out when the reply ends. Tapping it puts it
/// back in the field; Steer stops the reply to send it now.
struct QueuedFollowUpRow: View {
    let text: String
    let onTakeBack: () -> Void
    /// Left out once the message is already steering, or the reply has ended.
    let onSteer: (() -> Void)?
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onTakeBack) {
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .accessibilityHidden(true)
                    Text(text.split(whereSeparator: \.isNewline).joined(separator: " "))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Queued message: \(text)")
            .accessibilityHint("Sent when the reply ends. Tap to put it back in the message field.")

            if let onSteer {
                Button(action: onSteer) {
                    Label("Steer", systemImage: "arrow.turn.down.right")
                        .fixedSize()
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Stops the reply and sends this message next")
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove queued message")
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(Theme.mutedForeground)
        .padding(.leading, 6)
    }
}

/// The generated picture the next message changes, until it is sent or
/// taken off.
struct ImageEditRow: View {
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo")
                .accessibilityHidden(true)
            Text("Editing image")
            Spacer()
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Laid out as 28 by 28; taps land on all 44 points.
            .padding(-8)
            .accessibilityLabel("Stop editing image")
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(Theme.mutedForeground)
        .padding(.leading, 6)
    }
}
