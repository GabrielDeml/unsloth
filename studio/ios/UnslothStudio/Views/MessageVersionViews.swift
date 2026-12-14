// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

// MARK: - Version picker

/// "‹ 2/3 ›" under a message that has other versions: an edited question or
/// a regenerated reply. Hidden for messages with a single version.
struct VersionPicker: View {
    @Environment(AppModel.self) private var app
    let messageID: String

    var body: some View {
        if let position = app.chat.versionPositions[messageID] {
            let enabled = !app.chat.isGenerating
            HStack(spacing: 0) {
                step(-1, systemImage: "chevron.left", enabled: enabled && position.number > 1)
                Text("\(position.number)/\(position.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.iconForeground)
                    .fixedSize()
                    // The arrows' tap areas reach under it.
                    .allowsHitTesting(false)
                step(1, systemImage: "chevron.right", enabled: enabled && position.number < position.count)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Version \(position.number) of \(position.count)")
            .accessibilityAdjustableAction { direction in
                guard enabled else { return }
                switch direction {
                case .increment: app.chat.showVersion(of: messageID, step: 1)
                case .decrement: app.chat.showVersion(of: messageID, step: -1)
                @unknown default: break
                }
            }
        }
    }

    private func step(_ step: Int, systemImage: String, enabled: Bool) -> some View {
        Button {
            app.chat.showVersion(of: messageID, step: step)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Laid out as 28 by 34; taps land on all 44 points.
        .padding(.horizontal, -8)
        .padding(.vertical, -5)
        .foregroundStyle(Theme.iconForeground)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
    }
}

// MARK: - Continue

/// Resumes the last reply when it stopped early, as a new version of it.
struct ContinueReplyButton: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage

    var body: some View {
        if app.chat.canSend, app.chat.hasModel {
            Button {
                app.chat.continueReply(message)
                Haptics.tap()
            } label: {
                Label("Continue", systemImage: "arrow.forward")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .frame(minHeight: 34)
                    .foregroundStyle(Theme.foreground)
                    .background(Theme.secondary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Picks the reply up where it stopped")
        }
    }
}

// MARK: - Response details

/// Which model answered and when, with the reply's token figures.
struct ResponseDetailsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let message: ChatMessage

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Model", value: modelName ?? "Not recorded")
                    if let providerName {
                        LabeledContent("Provider", value: providerName)
                    }
                    LabeledContent("Time") {
                        Text(message.finishedAt ?? message.createdAt, format: .dateTime.day().month().year().hour().minute())
                    }
                }
                if let stats = message.stats {
                    let rows = Self.figures(stats)
                    if !rows.isEmpty {
                        Section {
                            ForEach(rows, id: \.label) { row in
                                LabeledContent(row.label, value: row.value)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Response details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// The model's name, as the web app shows it.
    private var modelName: String? {
        guard let stamp = message.modelStamp else { return nil }
        if let label = stamp.label { return label }
        if let external = stamp.external { return external.modelID }
        return app.chat.models.first { $0.loadID == stamp.modelID }?.displayName ?? LocalModel.shortName(stamp.modelID)
    }

    private var providerName: String? {
        guard let stamp = message.modelStamp else { return nil }
        if let external = stamp.external {
            return stamp.providerName
                ?? app.chat.connections.first { $0.id == external.providerID }?.name
                ?? stamp.providerType
        }
        return "Local model"
    }

    private static func figures(_ stats: GenerationStats) -> [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        if let tokens = stats.completionTokens {
            rows.append(("Output tokens", tokens.formatted()))
        }
        if let tokens = stats.promptTokens {
            rows.append(("Prompt tokens", tokens.formatted()))
        }
        if let rate = stats.tokensPerSecond {
            rows.append(("Speed", String(format: "%.1f tok/s", rate)))
        }
        if let seconds = stats.durationSeconds, seconds.isFinite, seconds > 0 {
            rows.append(("Generation time", seconds < 60
                ? String(format: "%.1f s", seconds)
                : "\(Int(seconds) / 60) min \(Int(seconds) % 60) s"))
        }
        return rows
    }
}
