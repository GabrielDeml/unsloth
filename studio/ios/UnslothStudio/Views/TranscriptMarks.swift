// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// "Old model → new model" above the question the new model answered.
struct ModelSwitchCaption: View {
    let change: ModelSwitch

    var body: some View {
        HStack(spacing: 6) {
            Text(change.from)
                .truncationMode(.middle)
            Image(systemName: "arrow.right")
                .font(.caption2.weight(.semibold))
            Text(change.to)
                .truncationMode(.middle)
        }
        .lineLimit(1)
        .font(.caption)
        .foregroundStyle(Theme.mutedForeground)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 56)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Model switched from \(change.from) to \(change.to)")
    }
}

/// "Sent by scheduled task" above a question a task run sent.
struct ScheduledTaskCaption: View {
    var body: some View {
        Label("Sent by scheduled task", systemImage: "clock")
            .lineLimit(1)
            .font(.caption)
            .foregroundStyle(Theme.mutedForeground)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 56)
    }
}

/// Closes the history a fork copied, naming the chat it came from, which
/// it opens while that chat is still in the list.
struct ForkDivider: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let source = app.chat.forkSource
        HStack(spacing: 10) {
            rule
            Group {
                if let source {
                    Button {
                        app.chat.open(source)
                    } label: {
                        label("Forked from \(source.title)")
                            .underline()
                            .foregroundStyle(Theme.foreground)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the chat this was forked from")
                } else {
                    label("Continued from chat")
                }
            }
            .layoutPriority(1)
            rule
        }
        .font(.caption)
        .foregroundStyle(Theme.mutedForeground)
        .frame(maxWidth: .infinity)
    }

    private func label(_ title: String) -> some View {
        Label(title, systemImage: "arrow.triangle.branch")
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
    }

    private var rule: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(height: 0.5)
            .frame(minWidth: 16, maxWidth: .infinity)
    }
}
