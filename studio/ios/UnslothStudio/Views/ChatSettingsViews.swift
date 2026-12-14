// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

// MARK: - This chat

/// The open chat's own settings, saved with the chat on the server so they
/// apply wherever it is opened, as in the web app.
struct ThisChatSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var samplingExpanded = false

    private var chat: ChatStore { app.chat }

    var body: some View {
        // An archived chat being read keeps its settings until it is restored.
        if let thread = chat.currentThread, !chat.openChatIsArchived {
            let resolved = chat.resolvedSettings(for: thread)
            Section {
                TextField(
                    "You are a helpful assistant.",
                    text: Binding(
                        get: { chat.resolvedSettings(for: chat.currentThread).systemPrompt },
                        set: { chat.setSystemPrompt($0, ofThread: thread.id) }
                    ),
                    axis: .vertical
                )
                .lineLimit(3...8)
                .accessibilityLabel("System prompt for this chat")

                if takes(.temperature) {
                    Toggle("Use the model's default temperature", isOn: Binding(
                        get: { chat.resolvedSettings(for: chat.currentThread).sampling[.temperature] == nil },
                        set: { chat.setTemperature($0 ? nil : recommendedTemperature, ofThread: thread.id) }
                    ))
                }
                if takes(.temperature), let temperature = resolved.sampling[.temperature] {
                    SliderRow(
                        title: "Temperature",
                        value: Binding(
                            get: { temperature },
                            set: { chat.setTemperature($0, ofThread: thread.id) }
                        ),
                        range: chat.cloudModel?.isOnDevice == true ? 0...1 : 0...2,
                        step: 0.05
                    )
                }

                if chat.reasoningControls?.levels.isEmpty == false {
                    ThinkingPicker(chat: chat)
                } else if chat.reasoningControls?.showsToggle == true {
                    Toggle("Think before answering", isOn: Binding(
                        get: { chat.thinkingEnabled },
                        set: { chat.setThinking($0) }
                    ))
                } else if chat.reasoningControls != nil {
                    LabeledContent("Thinking", value: "Always on")
                }
                if chat.preservesThinking != nil {
                    Toggle(isOn: Binding(
                        get: { chat.preservesThinking ?? false },
                        set: { on in Task { await chat.setPreserveThinking(on) } }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Preserve thinking")
                            Text("Keeps earlier replies' thinking in the prompt. Applies to every chat.")
                                .font(.caption)
                                .foregroundStyle(Theme.mutedForeground)
                        }
                    }
                }

                // Some cloud models take none of these and no seed.
                let samplingRows = AdvancedSamplingSection.rows.filter { takes($0.key) }
                if !samplingRows.isEmpty || chat.modelTakesSeed {
                    DisclosureGroup("Sampling for this chat", isExpanded: $samplingExpanded) {
                        ForEach(samplingRows) { row in
                            samplingRow(row, threadID: thread.id)
                        }
                        if chat.modelTakesSeed {
                            Toggle("Fixed seed", isOn: Binding(
                                get: { chat.resolvedSettings(for: chat.currentThread).seed != nil },
                                set: { on in
                                    let seed = chat.resolvedSettings(for: chat.currentThread).seed ?? 42
                                    chat.setSeed(on ? seed : nil, ofThread: thread.id)
                                }
                            ))
                            if let seed = resolved.seed {
                                LabeledContent("Seed") {
                                    TextField("Seed", value: Binding(
                                        get: { seed },
                                        set: { chat.setSeed(min(max($0, 0), SamplingKey.seedRange.upperBound), ofThread: thread.id) }
                                    ), format: .number.grouping(.never))
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .monospacedDigit()
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("This chat")
            } footer: {
                Text("Saved with this chat, so it applies wherever you open it.")
            }
        }
    }

    private var recommendedTemperature: Double {
        chat.recommendedSampling(.temperature) ?? 0.7
    }

    /// As in the web app, a cloud model shows only what its provider takes.
    private func takes(_ key: SamplingKey) -> Bool {
        chat.cloudModel?.takesSampling(key) ?? true
    }

    /// One sampling value, showing what replies use; moving the slider makes
    /// it the chat's own, and "Use default" hands it back.
    private func samplingRow(_ row: AdvancedSamplingSection.Row, threadID: String) -> some View {
        let key = row.key
        var ownValue: Double? {
            if case .value(let value) = chat.currentThread?.settings?.sampling(key) { return value }
            return nil
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(row.title)
                Spacer()
                if ownValue != nil {
                    Button("Use default") { chat.setSampling(key, to: nil, ofThread: threadID) }
                        .buttonStyle(.borderless)
                } else {
                    Text("Default")
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
            SliderRow(
                title: row.title,
                showsTitle: false,
                value: Binding(
                    get: { ownValue ?? usedValue(key) },
                    set: { chat.setSampling(key, to: $0, ofThread: threadID) }
                ),
                range: key == .topK ? 0...100 : key.bounds,
                step: row.step
            )
        }
    }

    /// What a reply uses where the chat sets nothing: this device's value,
    /// else the model's recommendation, else where the Advanced slider starts.
    private func usedValue(_ key: SamplingKey) -> Double {
        if let value = chat.resolvedSettings(for: chat.currentThread).sampling[key] { return value }
        return chat.recommendedSampling(key) ?? AdvancedSamplingSection.startingValue(key)
    }
}

// MARK: - Advanced sampling

/// Sampling values beyond temperature for chats on this device. Each is
/// sent only once switched on, so models otherwise keep their own
/// recommended values.
struct AdvancedSamplingSection: View {
    @Environment(AppModel.self) private var app
    @State private var isExpanded = false

    private var settings: ChatSettings { app.chat.settings }

    struct Row: Identifiable {
        let key: SamplingKey
        let title: String
        let step: Double
        var id: SamplingKey { key }
    }

    static let rows = [
        Row(key: .topP, title: "Top P", step: 0.01),
        Row(key: .topK, title: "Top K", step: 1),
        Row(key: .minP, title: "Min P", step: 0.01),
        Row(key: .repetitionPenalty, title: "Repetition penalty", step: 0.01),
        Row(key: .presencePenalty, title: "Presence penalty", step: 0.05),
    ]

    var body: some View {
        Section {
            DisclosureGroup("Advanced", isExpanded: $isExpanded) {
                ForEach(Self.rows) { row in
                    Toggle(row.title, isOn: isSet(row.key))
                    if let value = settings.advancedSampling[row.key.rawValue] {
                        SliderRow(
                            title: row.title,
                            showsTitle: false,
                            value: Binding(
                                get: { value },
                                set: { settings.advancedSampling[row.key.rawValue] = $0 }
                            ),
                            range: row.key == .topK ? 0...100 : row.key.bounds,
                            step: row.step
                        )
                    }
                }
                if app.chat.modelTakesSeed {
                    Toggle("Fixed seed", isOn: Binding(
                        get: { settings.seed != nil },
                        set: { settings.seed = $0 ? 42 : nil }
                    ))
                    if settings.seed != nil {
                        LabeledContent("Seed") {
                            TextField("Seed", value: seedBinding, format: .number.grouping(.never))
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                        }
                    }
                }
            }
        } footer: {
            Text("For new chats from this device, and chats that don't set their own. A cloud model gets only the values its provider takes, and no seed. Settings that are off keep each model's recommended values.")
        }
    }

    private func isSet(_ key: SamplingKey) -> Binding<Bool> {
        Binding(
            get: { settings.advancedSampling[key.rawValue] != nil },
            set: { on in
                if on {
                    settings.advancedSampling[key.rawValue] = app.chat.recommendedSampling(key) ?? Self.startingValue(key)
                } else {
                    settings.advancedSampling[key.rawValue] = nil
                }
            }
        )
    }

    private var seedBinding: Binding<Int> {
        Binding(
            get: { settings.seed ?? 0 },
            set: { settings.seed = min(max($0, 0), SamplingKey.seedRange.upperBound) }
        )
    }

    static func startingValue(_ key: SamplingKey) -> Double {
        switch key {
        case .topP: return 0.95
        case .topK: return 40
        case .minP: return 0.05
        case .repetitionPenalty: return 1.1
        case .presencePenalty: return 0.5
        case .temperature: return 0.7
        }
    }
}

/// A slider with its value, under its title or, where the row above
/// already names it, beside the value alone.
struct SliderRow: View {
    let title: String
    var showsTitle = true
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        if showsTitle {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                    Spacer()
                    valueLabel
                }
                .accessibilityHidden(true)
                slider
            }
        } else {
            HStack(spacing: 12) {
                slider
                valueLabel
                    .frame(minWidth: 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }

    private var slider: some View {
        Slider(value: $value, in: range, step: step)
            .accessibilityLabel(title)
            .accessibilityValue(formatted)
    }

    private var valueLabel: some View {
        Text(formatted)
            .monospacedDigit()
            .foregroundStyle(Theme.mutedForeground)
    }

    private var formatted: String {
        step >= 1
            ? Int(value.rounded()).formatted()
            : value.formatted(.number.precision(.fractionLength(2)))
    }
}

// MARK: - The chat's model

/// Offers the model the open chat was last used with when it is on the
/// server but not loaded, instead of loading it on open. Also says when the
/// chat's cloud model is no longer offered by its connection.
struct ChatModelHintBar: View {
    @Environment(AppModel.self) private var app
    var onChooseModel: () -> Void
    /// The chat and model whose "no longer offered" notice was closed.
    @State private var dismissedNotice: String?

    var body: some View {
        if let model = app.chat.openChatModelHint?.model {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(Theme.mutedForeground)
                    .accessibilityHidden(true)
                Text("This chat used \(model.displayName)")
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button("Load") {
                    Haptics.tap()
                    Task {
                        // A model with several downloaded sizes is chosen in the list.
                        let loaded = await app.chat.loadHintedModel()
                        if !loaded { onChooseModel() }
                    }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .tint(Theme.primary)
                Button {
                    app.chat.dismissModelHint()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.mutedForeground)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border, lineWidth: 0.5))
            .accessibilityElement(children: .contain)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .frame(maxWidth: 760)
        } else if let thread = app.chat.currentThread, dismissedNotice != thread.id + thread.modelID,
                  let unoffered = app.chat.openChatUnofferedCloudModel {
            unofferedBar(unoffered, key: thread.id + thread.modelID)
        }
    }

    /// The chat's cloud model is gone from its connection. Any other model
    /// can still be picked; this only says why the chat's own is not in use.
    private func unofferedBar(_ unoffered: (model: String, note: String), key: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Theme.mutedForeground)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("This chat used \(unoffered.model)")
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(2)
                Text(unoffered.note)
                    .font(.caption)
                    .foregroundStyle(Theme.mutedForeground)
            }
            Spacer(minLength: 4)
            Button("Choose") {
                Haptics.tap()
                onChooseModel()
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .tint(Theme.primary)
            .accessibilityLabel("Choose another model")
            Button {
                dismissedNotice = key
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.mutedForeground)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .frame(maxWidth: 760)
    }
}

// MARK: - Context usage

/// A thin ring on the model button once the chat fills most of the model's
/// context, the point where older turns start to be left out.
struct ContextUsageRing: View {
    let used: Int
    let window: Int

    static func shows(used: Int, window: Int) -> Bool {
        window > 0 && Double(used) / Double(window) > 0.7
    }

    private var fraction: Double { min(1, Double(used) / Double(window)) }

    var body: some View {
        ZStack {
            Circle().stroke(Theme.border, lineWidth: 2)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(fraction > 0.85 ? Theme.destructive : Theme.mutedForeground,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 13, height: 13)
        .accessibilityElement()
        .accessibilityLabel("Context \(Int((fraction * 100).rounded())) percent full")
    }
}

/// Opens the context details. The sheet hangs off the model picker, not
/// off the label: a sheet presented from a list row is rebuilt whenever
/// the row is, which would start its count again each time.
private struct ShowContextDetailsKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var showContextDetails: (() -> Void)? {
        get { self[ShowContextDetailsKey.self] }
        set { self[ShowContextDetailsKey.self] = newValue }
    }
}

/// "12K of 32K tokens used in this chat (38%)", for the model picker. Tap
/// for what fills the context.
struct ContextUsageLabel: View {
    let used: Int
    let window: Int
    @Environment(\.showContextDetails) private var showDetails

    var body: some View {
        let share = (Double(used) / Double(max(window, 1))).formatted(.percent.precision(.fractionLength(0)))
        Button {
            showDetails?()
        } label: {
            HStack(spacing: 4) {
                Text("\(Self.count(used)) of \(Self.count(window)) tokens used in this chat (\(share))")
                    .monospacedDigit()
                Image(systemName: "info.circle")
                    .accessibilityHidden(true)
            }
            .font(.caption)
            .foregroundStyle(Double(used) / Double(max(window, 1)) > 0.85 ? Theme.destructive : Theme.mutedForeground)
        }
        .buttonStyle(.borderless)
        .accessibilityHint("Shows what fills the context")
    }

    private static func count(_ value: Int) -> String {
        value < 10_000 ? value.formatted() : value.formatted(.number.notation(.compactName))
    }
}

// MARK: - Shortened context

/// Marks where the server started leaving older turns out of the model's
/// context, above the question whose reply it happened in.
struct CompactionDivider: View {
    let truncation: JSONValue

    var body: some View {
        HStack(spacing: 10) {
            line
            Label(ContextTruncation.label(truncation), systemImage: "arrow.up.and.down.text.horizontal")
                .font(.caption)
                .foregroundStyle(Theme.mutedForeground)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .fixedSize()
            line
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ContextTruncation.explanation(truncation))
        .contextMenu {
            Text(ContextTruncation.explanation(truncation))
        }
    }

    private var line: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(height: 0.5)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Replies running during a model change

/// Asks before stopping the replies that block a model load or unload.
struct ModelSwapConfirmationModifier: ViewModifier {
    @Environment(AppModel.self) private var app
    /// Off while a sheet above this view shows the question instead.
    var isEnabled = true
    var onFailure: (String) -> Void = { _ in }
    /// The confirmed load went through and its model now serves.
    var onLoaded: () -> Void = {}

    func body(content: Content) -> some View {
        let chat = app.chat
        content.alert(
            chat.swapConfirmation?.title ?? "",
            isPresented: Binding(
                get: { isEnabled && chat.swapConfirmation != nil },
                set: { if !$0 { chat.swapConfirmation = nil } }
            ),
            presenting: chat.swapConfirmation
        ) { confirmation in
            Button(confirmation.confirmTitle, role: .destructive) {
                Task {
                    if let failure = await chat.confirmModelSwap(confirmation) {
                        onFailure(failure)
                    } else if case .load(let model, _, _) = confirmation.action, chat.status?.isServing(model) == true {
                        onLoaded()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
    }
}

extension View {
    func modelSwapConfirmation(
        isEnabled: Bool = true,
        onLoaded: @escaping () -> Void = {},
        onFailure: @escaping (String) -> Void = { _ in }
    ) -> some View {
        modifier(ModelSwapConfirmationModifier(isEnabled: isEnabled, onFailure: onFailure, onLoaded: onLoaded))
    }
}
