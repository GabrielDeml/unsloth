// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// A Deep Research run in place of its reply while it runs: its state, the
/// plan to approve, then what it is searching and reading, with Stop. The
/// finished report replaces the card as an ordinary reply.
struct ResearchCard: View {
    @Environment(AppModel.self) private var app
    let run: ResearchRun

    private var chat: ChatStore { app.chat }
    private var isPending: Bool { chat.research.pendingRunIDs.contains(run.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if run.status == "awaiting_approval" {
                plan
            } else {
                progress
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Deep research")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "binoculars")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.primary)
                .accessibilityHidden(true)
            Text("Deep research")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.foreground)
            Text(run.statusTitle)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.mutedForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Theme.secondary, in: Capsule())
        }
    }

    // MARK: Plan

    private var plan: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = run.planTitle {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.foreground)
            }
            Text("Research starts only after you approve the plan.")
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
            ForEach(Array(run.planSteps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.primary)
                        .frame(minWidth: 16, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(.subheadline)
                            .foregroundStyle(Theme.foreground)
                        if !step.query.isEmpty, step.query != step.title {
                            Text(step.query)
                                .font(.footnote)
                                .foregroundStyle(Theme.mutedForeground)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { planButtons }
                VStack(alignment: .leading, spacing: 8) { planButtons }
            }
            .buttonStyle(.plain)
            .disabled(isPending)
        }
    }

    @ViewBuilder
    private var planButtons: some View {
        Button { chat.approveResearch(run) } label: {
            capsule("Start research", primary: true)
        }
        Button { chat.stopResearch(run) } label: {
            capsule("Cancel", primary: false)
        }
        .accessibilityHint("Stops the research without running it")
    }

    // MARK: Progress

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if run.status != "paused" {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(run.activity(live: chat.research.activity[run.id]))
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(3)
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(run.progressSummary(now: context.date))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.mutedForeground)
            }
            if run.status != "cancelling" {
                Button { chat.stopResearch(run) } label: {
                    capsule("Stop", primary: false)
                }
                .buttonStyle(.plain)
                .disabled(isPending)
                .accessibilityHint("Stops the research. What it gathered so far is not kept as a report")
            }
        }
    }

    private func capsule(_ title: String, primary: Bool) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .foregroundStyle(primary ? Theme.primaryForeground : Theme.foreground)
            .background(primary ? Theme.primary : Theme.secondary, in: Capsule())
            .opacity(isPending ? 0.5 : 1)
    }
}

/// Under a research reply that stopped or failed: runs it again.
struct ResearchRetryButton: View {
    @Environment(AppModel.self) private var app
    let run: ResearchRun

    var body: some View {
        Button { app.chat.retryResearch(run) } label: {
            Label("Retry research", systemImage: "arrow.clockwise")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.mutedForeground)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(app.chat.research.pendingRunIDs.contains(run.id) || !app.chat.canSend)
        .padding(.top, -12)
        .accessibilityHint("Runs the research again")
    }
}
