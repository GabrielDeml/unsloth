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
                    let requested = requestedModel
                    LabeledContent("Model", value: requested?.answered ?? modelName ?? "Not recorded")
                    if let requested {
                        LabeledContent("Requested", value: requested.name)
                    }
                    if let providerName {
                        LabeledContent("Provider", value: providerName)
                    }
                    LabeledContent("Time") {
                        Text(message.finishedAt ?? message.createdAt, format: .dateTime.day().month().year().hour().minute())
                    }
                }
                let rows = figures
                if !rows.isEmpty {
                    Section {
                        ForEach(rows, id: \.label) { row in
                            LabeledContent(row.label, value: row.value)
                        }
                    }
                }
                if let tools = toolsCalled {
                    Section {
                        LabeledContent("Tools called", value: tools)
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

    /// The model asked for and the one that answered, when a provider
    /// routed the request to another (a dated version of an alias, say).
    /// Local replies are left out: the server names a model loaded from a
    /// path by its public id, which is not a different model.
    private var requestedModel: (name: String, answered: String)? {
        guard let details = message.responseDetails, let requested = details["modelId"].string,
              let name = ModelStamp(modelID: requested, providerType: nil).external?.modelID,
              let answered = details["responseModelId"].string, !answered.isEmpty, name != answered else { return nil }
        return (name, answered)
    }

    private var figures: [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        let stats = message.stats
        let timings = message.serverTimings ?? .null
        if let tokens = stats?.completionTokens {
            rows.append(("Output tokens", tokens.formatted()))
        }
        if let tokens = stats?.promptTokens {
            rows.append(("Prompt tokens", tokens.formatted()))
        }
        // An explicit cache_n of 0 is not replaced by the context usage, as in the web app.
        if let cached = timings["cache_n"].int ?? message.contextUsage?.cachedTokens, cached > 0 {
            rows.append(("Cache hits", cached.formatted()))
        }
        if let written = message.contextUsage?.cacheWriteTokens, written > 0 {
            rows.append(("Cache writes", written.formatted()))
        }
        if let rate = stats?.tokensPerSecond {
            rows.append(("Speed", String(format: "%.1f tok/s", rate)))
        }
        if let first = message.streamTiming?["firstTokenTime"].double, first.isFinite, first >= 0 {
            rows.append(("First token", first < 1000 ? "\(Int(first.rounded())) ms" : String(format: "%.2f s", first / 1000)))
        }
        if (timings["prompt_n"].double ?? 0) > 1, let rate = timings["prompt_per_second"].double, rate.isFinite, rate > 0 {
            rows.append(("Prompt speed", String(format: "%.1f tok/s", rate)))
        }
        if let seconds = stats?.durationSeconds, seconds.isFinite, seconds > 0 {
            rows.append(("Generation time", seconds < 60
                ? String(format: "%.1f s", seconds)
                : "\(Int(seconds) / 60) min \(Int(seconds) % 60) s"))
        }
        if let reason = stopReason {
            rows.append(("Stop reason", reason))
        }
        return rows
    }

    /// How the model ended, in the web app's words; a stop by the user wins.
    private var stopReason: String? {
        if message.incompleteReason == "cancelled" { return "Stopped by you" }
        switch message.stats?.finishReason {
        case "stop": return "End of turn"
        case "length": return "Length limit"
        case "tool_calls", "function_call": return "Tool call"
        case "content_filter": return "Content filter"
        // Other early ends already have their note under the reply.
        case let reason? where reason != message.incompleteReason: return reason
        default: return nil
        }
    }

    /// The tools the reply called, named as the web app names them.
    private var toolsCalled: String? {
        var calls: [(name: String, provenance: JSONValue?)] = []
        for case .toolCall(let call) in message.parts where !calls.contains(where: { $0.name == call.name }) {
            calls.append((call.name, call.provenance))
        }
        let recorded = message.responseDetails?["toolCalls"].array.compactMap(\.string) ?? []
        if !recorded.isEmpty {
            calls = recorded.map { name in (name, calls.first { $0.name == name }?.provenance) }
        }
        var names: [String] = []
        for call in calls where !call.name.isEmpty {
            let name = Self.toolLabels[call.name.lowercased()]
                ?? ToolEnvelope.mcpTitle(toolName: call.name, provenance: call.provenance).map { "MCP: \($0)" }
                ?? ToolSummary.readableName(call.name)
            if !names.contains(name) { names.append(name) }
        }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private static let toolLabels = [
        "web_search": "Search", "web_fetch": "Fetch", "code_execution": "Code", "python": "Python",
        "terminal": "Terminal", "edit_file": "Edit", "image_generation": "Images", "generate_image": "Images",
        "generate_video": "Video", "search_knowledge_base": "Docs", "render_html": "Canvas",
    ]
}
