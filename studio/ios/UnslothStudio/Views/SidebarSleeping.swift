// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// A chat in the Sleeping group: its title and when it comes back.
struct SleepingChatRow: View {
    let title: String
    /// Nil while it sleeps until its reply ends.
    let wakesAt: Date?
    let selected: Bool
    /// Whether it is picked, while chats are being selected.
    var checked: Bool?
    let onOpen: () -> Void

    private var wakeText: String {
        wakesAt.map { SleepTime.text($0, now: Date()) } ?? "Until it finishes"
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                if let checked {
                    SelectionMark(checked: checked)
                }
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // The title shortens first: the wake time is what this list is for.
                Text(wakeText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 40)
            .background(
                (checked ?? selected) ? Theme.accent : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 10, style: .continuous))
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(wakesAt == nil ? "Sleeping until it finishes" : "Wakes \(wakeText)")
        .accessibilityAddTraits((checked ?? selected) ? .isSelected : [])
    }
}

/// The "Sleep" submenu of a chat's menu: the web app's quick times, "When
/// this chat finishes" while it is replying, and a custom time.
struct SleepMenu: View {
    /// Not for a compare chat: its models answer one after the other, and
    /// the gap would read as finished, as the web app notes.
    let offersReplyEnd: Bool
    let onSleep: (SleepTarget) -> Void
    let onCustom: () -> Void

    var body: some View {
        let now = Date()
        Menu {
            ForEach(SleepPreset.presets(now: now)) { preset in
                Button {
                    // The menu may have been drawn a while ago; the time is
                    // taken from when it was picked.
                    let date = SleepPreset.presets(now: Date()).first { $0.id == preset.id }?.date ?? preset.date
                    onSleep(.until(date))
                } label: {
                    Text(preset.title)
                    Text(SleepTime.text(preset.date, now: now))
                }
            }
            if offersReplyEnd {
                Divider()
                Button("When this chat finishes") { onSleep(.replyEnds) }
            }
            Divider()
            Button("Custom…", action: onCustom)
        } label: {
            Label("Sleep", systemImage: "moon.zzz")
        }
    }
}

/// Picks a day and time to sleep until; starts at tomorrow morning.
struct SleepUntilSheet: View {
    let onSleep: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var date = SleepPreset.customStart(now: Date())
    /// The earliest time offered: when the sheet opened.
    @State private var opened = Date()
    /// Read again when the chosen time passes, so Sleep turns off then.
    @State private var now = Date()

    private var isInFuture: Bool { date > now }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    DatePicker("Wake at", selection: $date, in: opened..., displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.graphical)
                        .tint(Theme.primary)
                    if !isInFuture {
                        Text("Pick a time later than now.")
                            .font(.footnote)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Sleep until")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sleep") {
                        guard date > Date() else { return }
                        onSleep(date)
                        dismiss()
                    }
                    .disabled(!isInFuture)
                }
            }
        }
        .presentationDragIndicator(.visible)
        .task(id: date) {
            now = Date()
            let wait = date.timeIntervalSince(now)
            guard wait > 0 else { return }
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { now = Date() }
        }
    }
}
