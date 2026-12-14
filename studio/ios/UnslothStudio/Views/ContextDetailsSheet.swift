// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// What the context indicator stands for, as the web app's context panel
/// shows it: how full the model's window is, what fills it (counted again
/// by the loaded model), and the last reply's token counts.
struct ContextDetailsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    private enum Count {
        case loading
        case done(ContextBreakdown)
        case failed(String)
        case none
    }

    @State private var count = Count.loading

    var body: some View {
        let chat = app.chat
        NavigationStack {
            List {
                if case .done(let breakdown) = count {
                    Section { summary(used: breakdown.used, window: breakdown.window) }
                    compactionSection(used: breakdown.used, window: breakdown.window)
                    breakdownSection(breakdown)
                } else {
                    if let usage = chat.openChatContextUsage {
                        Section { summary(used: usage.used, window: usage.window) }
                        compactionSection(used: usage.used, window: usage.window)
                    }
                    countStatusSection
                }
                lastReplySection
            }
            .navigationTitle("Context")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        // Counted again once a reply that held the count back has finished.
        .task(id: [chat.currentThreadID ?? "", chat.contextBreakdownUnavailable ?? "countable"]) { await countContext() }
    }

    private func summary(used: Int, window: Int) -> some View {
        let fraction = min(1, Double(used) / Double(max(window, 1)))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(used.formatted()) / \(window.formatted()) tokens")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mutedForeground)
            }
            .monospacedDigit()
            ProgressView(value: fraction)
                .tint(fraction > 0.85 ? Theme.destructive : Theme.primary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(used.formatted()) of \(window.formatted()) tokens used")
        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }

    /// Near the limit, the chat menu's "Compact now" offered here too.
    @ViewBuilder
    private func compactionSection(used: Int, window: Int) -> some View {
        let chat = app.chat
        if Double(used) / Double(max(window, 1)) > 0.85, let thread = chat.currentThread,
           chat.offersCompaction(thread), !chat.openChatIsArchived {
            let pending = "This chat compacts with your next message."
            if chat.openChatCompactionPending {
                // A local model's count already says so below.
                if chat.contextBreakdownUnavailable != pending {
                    Section { note(pending) }
                }
            } else {
                Section {
                    note("Close to the context limit. Older messages will be left out or the reply may stop.")
                    Button("Compact now", systemImage: "arrow.down.right.and.arrow.up.left") {
                        guard chat.requestCompaction(of: thread) else { return }
                        let summarizes = chat.cloudModel != nil
                        // After the sheet has closed: VoiceOver reads the
                        // control it returns to first and would cut this off.
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(700))
                            AccessibilityNotification.Announcement(
                                summarizes
                                    ? "Your next message will be sent with a summary of the older messages."
                                    : "Your next message will start a fresh context."
                            ).post()
                        }
                        dismiss()
                    }
                    .disabled(!chat.canCompact(thread))
                }
            }
        }
    }

    @ViewBuilder
    private func breakdownSection(_ breakdown: ContextBreakdown) -> some View {
        Section {
            row("System", breakdown.system)
            row("Tools (\(breakdown.toolCount))", breakdown.tools)
            row("Messages", breakdown.messages)
            if let reserved = breakdown.reserved {
                row("Free before compaction", breakdown.free)
                row("Reserved for reply", reserved)
            } else {
                row("Free", breakdown.free)
            }
        } header: {
            Text("In the context")
        } footer: {
            if let compactAt = breakdown.compactAt {
                Text("Compacts automatically at \(compactAt.formatted()) tokens.")
            }
        }
    }

    @ViewBuilder
    private var countStatusSection: some View {
        switch count {
        case .loading:
            if let reason = app.chat.contextBreakdownUnavailable {
                if !reason.isEmpty {
                    Section { note(reason) }
                }
            } else {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        note("Counting…")
                    }
                }
            }
        case .failed(let message):
            Section { note(message) }
        case .done, .none:
            EmptyView()
        }
    }

    /// The last reply's figures, read as the web app reads them
    /// (`contextUsageRows`).
    @ViewBuilder
    private var lastReplySection: some View {
        let chat = app.chat
        if let usage = chat.openChatLastContextUsage {
            let summed = chat.cloudModel != nil || chat.status?.engine != "auto"
            let describes = usage.contextTokens.map {
                summed ? $0 == usage.promptTokens + usage.completionTokens : $0 >= usage.promptTokens
            } ?? true
            let compactions = chat.compactionNotices.count
            Section("Last reply") {
                if describes {
                    row("Prompt tokens", usage.promptTokens)
                    row("Completion", usage.contextTokens.map { $0 - usage.promptTokens } ?? usage.completionTokens)
                    if usage.cachedTokens > 0 { row("Cache hits", usage.cachedTokens) }
                    if usage.cacheWriteTokens > 0 { row("Cache writes", usage.cacheWriteTokens) }
                }
                if compactions > 0 { row("Compactions", compactions) }
                if let window = chat.openChatContextUsage?.window {
                    LabeledContent("Total", value: "\(usage.usedTokens.formatted()) / \(window.formatted())")
                        .monospacedDigit()
                }
            }
        }
    }

    private func row(_ title: String, _ tokens: Int) -> some View {
        LabeledContent(title, value: tokens.formatted())
            .monospacedDigit()
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Theme.mutedForeground)
    }

    private func countContext() async {
        count = .loading
        guard app.chat.contextBreakdownUnavailable == nil else { return }
        do {
            count = try await app.chat.countOpenChatContext().map(Count.done) ?? .none
        } catch is CancellationError {
        } catch let error as ContextCountError {
            count = .failed(error.localizedDescription)
        } catch {
            if ChatStore.isSessionError(error) {
                app.chat.report(error)
                count = .none
                return
            }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            count = .failed("Could not count this chat: \(message)")
        }
    }
}
