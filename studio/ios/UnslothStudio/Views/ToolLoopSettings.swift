// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The web app's Tools group in its chat settings: how Unsloth runs the
/// model's tool calls. Saved with the account, as the web app saves it.
struct ToolLoopSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var isExpanded = false
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        let chat = app.chat
        if chat.hasReadToolLoopSettings, chat.runsStudioToolLoop {
            let account = chat.accountChatDefaults
            Section {
                DisclosureGroup("Tools", isExpanded: $isExpanded) {
                    // A cloud model's provider repairs and retries its own calls.
                    if chat.cloudModel == nil {
                        toggle(
                            "Auto-healing tool calls",
                            help: "Unsloth auto-fixes broken tool calls so inference output is never broken.",
                            isOn: account.autoHealToolCalls ?? true
                        ) { try await chat.saveToolLoopSetting(\.autoHealToolCalls, $0, as: "autoHealToolCalls") }
                        toggle(
                            "Nudge tool calls",
                            help: "When a tool call cannot be repaired, re-ask the model once so the intended tool still runs.",
                            isOn: account.nudgeToolCalls ?? true
                        ) { try await chat.saveToolLoopSetting(\.nudgeToolCalls, $0, as: "nudgeToolCalls") }
                    }
                    toggle(
                        "Deduplicate tool calls",
                        help: "Skips a tool call identical to one that already succeeded in this response and tells the model it was a duplicate. Turn off to let a repeated call run again.",
                        isOn: account.deduplicateToolCalls ?? true
                    ) { try await chat.saveToolLoopSetting(\.deduplicateToolCalls, $0, as: "deduplicateToolCalls") }
                    maxToolCallsRow(account.maxToolCalls ?? ChatStore.defaultMaxToolCalls, lifted: chat.toolCallCapLiftedHere)
                    LimitSlider(
                        title: "Max tool call duration",
                        help: "Per-call wall-clock limit. Python and Terminal calls still running when it elapses move to the background and keep running, and the model can check on or stop them. Other tools are stopped. Max waits for every call to finish.",
                        value: account.toolCallTimeout ?? ChatStore.defaultToolCallTimeout,
                        range: 1...30,
                        format: { $0 == 1 ? "1 minute" : "\($0) minutes" },
                        disabled: saving
                    ) { minutes in save { try await chat.saveToolLoopSetting(\.toolCallTimeout, minutes, as: "toolCallTimeout") } }
                    if let failure {
                        Text(failure)
                            .font(.footnote)
                            .foregroundStyle(Theme.destructive)
                    }
                }
            } footer: {
                Text("For every chat on this account, in the web app too.")
            }
        }
    }

    private func maxToolCallsRow(_ value: Int, lifted: Bool) -> some View {
        LimitSlider(
            title: "Max tool calls per message",
            help: lifted
                ? "MCP is on in this chat, so it runs with no cap."
                : "Cap on tool calls the model may make within a single response. Off disables tool use; Max removes the cap.",
            value: lifted ? ChatStore.unlimitedToolLoop : value,
            range: 0...50,
            format: { $0 == 0 ? "Off" : "\($0)" },
            disabled: saving || lifted
        ) { count in save { try await app.chat.saveToolLoopSetting(\.maxToolCalls, count, as: "maxToolCallsPerMessage") } }
    }

    private func toggle(
        _ title: String, help: String, isOn: Bool, save change: @escaping (Bool) async throws -> Void
    ) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { on in save { try await change(on) } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(help)
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
            }
        }
        .disabled(saving)
    }

    private func save(_ change: @escaping () async throws -> Void) {
        guard !saving else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await change()
            } catch is CancellationError {
            } catch {
                if ChatStore.isSessionError(error) {
                    app.chat.report(error)
                } else {
                    failure = "Couldn't save. " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                }
            }
        }
    }
}

/// A whole-number limit as the web app's slider sets it: the step past the
/// range is "Max", saved as 9999. Saved when the drag ends.
private struct LimitSlider: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let help: String
    let value: Int
    let range: ClosedRange<Int>
    let format: (Int) -> String
    let disabled: Bool
    let save: (Int) -> Void

    /// The position while dragging.
    @State private var draft: Double?
    @State private var dragging = false

    private var maxPosition: Int { range.upperBound + 1 }

    private var position: Int {
        value >= ChatStore.unlimitedToolLoop ? maxPosition : min(max(value, range.lowerBound), range.upperBound)
    }

    var body: some View {
        let shown = draft.map { Int($0.rounded()) } ?? position
        // "10 minutes" beside the title squeezes both at the largest text sizes.
        let header = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout())
        VStack(alignment: .leading, spacing: 6) {
            header {
                Text(title)
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                Text(label(shown))
                    .monospacedDigit()
                    .foregroundStyle(Theme.mutedForeground)
            }
            .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { draft ?? Double(position) },
                    set: { new in
                        draft = new
                        // VoiceOver steps it without a drag.
                        if !dragging { commit() }
                    }
                ),
                in: Double(range.lowerBound)...Double(maxPosition),
                step: 1
            ) { editing in
                dragging = editing
                if !editing { commit() }
            }
            .accessibilityLabel(title)
            .accessibilityValue(label(shown))
            .disabled(disabled)
            Text(help)
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
        }
    }

    private func label(_ position: Int) -> String {
        position >= maxPosition ? "Max" : format(position)
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        let picked = Int(draft.rounded())
        let new = picked >= maxPosition ? ChatStore.unlimitedToolLoop : picked
        if new != value { save(new) }
    }
}
