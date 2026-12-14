// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// A Deep Research run in place of its reply while it runs: its state, the
/// plan to approve, then what it is searching and reading, with Stop. The
/// finished report replaces the card as an ordinary reply.
struct ResearchCard: View {
    @Environment(AppModel.self) private var app
    let run: ResearchRun
    @State private var editingPlan = false
    @State private var showingActivity = false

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
        .sheet(isPresented: $showingActivity) {
            ResearchActivitySheet(run: run)
        }
        .presentsOverChat(showingActivity)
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
        let draft = chat.researchPlanDraft(for: run)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let title = draft?.title ?? run.planTitle {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.foreground)
                }
                Spacer(minLength: 0)
                if run.planHash != nil {
                    Button { editingPlan = true } label: {
                        Label("Edit", systemImage: "pencil")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.primary)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isPending)
                    .accessibilityLabel("Edit plan")
                }
            }
            Text(draft == nil
                 ? "Research starts only after you approve the plan."
                 : "Edited. Research starts with your changes once you approve.")
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
            ForEach(Array((draft?.steps ?? run.planSteps).enumerated()), id: \.offset) { index, step in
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
        .sheet(isPresented: $editingPlan) {
            ResearchPlanEditor(start: chat.researchPlanDraft(for: run) ?? ResearchPlanDraft(run),
                               runID: run.id, maxSteps: run.maxPlanSteps)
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
            HStack(alignment: .center, spacing: 8) {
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
            HStack(spacing: 16) {
                if run.status != "cancelling" {
                    Button { chat.stopResearch(run) } label: {
                        capsule("Stop", primary: false)
                    }
                    .disabled(isPending)
                    .accessibilityHint("Stops the research. What it gathered so far is not kept as a report")
                }
                Button { showingActivity = true } label: {
                    Label("View activity", systemImage: "list.bullet")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.primary)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .accessibilityHint("Shows what the research searched and read")
            }
            .buttonStyle(.plain)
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

/// Edits a plan awaiting approval as the web app's plan review does: its
/// title, and each step's title and search query, which can be moved,
/// removed and added. Save keeps the edit; approving sends it.
struct ResearchPlanEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let runID: String
    let maxSteps: Int

    private struct EditedStep: Identifiable {
        let id = UUID()
        var title: String
        var query: String
    }

    @State private var original: ResearchPlanDraft
    @State private var title: String
    @State private var steps: [EditedStep]
    @State private var error: String?

    init(start: ResearchPlanDraft, runID: String, maxSteps: Int) {
        self.runID = runID
        self.maxSteps = maxSteps
        _original = State(initialValue: start)
        _title = State(initialValue: start.title)
        _steps = State(initialValue: start.steps.map { EditedStep(title: $0.title, query: $0.query) })
    }

    private var draft: ResearchPlanDraft {
        ResearchPlanDraft(
            title: title,
            steps: steps.map { ResearchRun.Step(title: $0.title, query: $0.query) },
            revision: original.revision
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.destructive)
                }
                Section("Title") {
                    TextField("Plan title", text: limited($title, ResearchPlanDraft.titleLimit), axis: .vertical)
                }
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    Section {
                        TextField("Step title", text: field(step.id, \.title, ResearchPlanDraft.titleLimit), axis: .vertical)
                        TextField("Search query", text: field(step.id, \.query, ResearchPlanDraft.queryLimit), axis: .vertical)
                            .font(.subheadline)
                    } header: {
                        HStack {
                            Text("Step \(index + 1)")
                            Spacer()
                            stepMenu(index)
                        }
                    }
                }
                Section {
                    Button {
                        steps.append(EditedStep(title: "New research step", query: ""))
                    } label: {
                        Label("Add step", systemImage: "plus")
                    }
                    .disabled(steps.count >= maxSteps)
                } footer: {
                    if !draft.isComplete {
                        Text("The plan and each step need a title, and each step a search query.")
                    }
                }
            }
            .navigationTitle("Edit plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!draft.isComplete)
                }
            }
        }
        .interactiveDismissDisabled(draft != original)
    }

    private func stepMenu(_ index: Int) -> some View {
        Menu {
            Button("Move up", systemImage: "arrow.up") { move(index, by: -1) }
                .disabled(index == 0)
            Button("Move down", systemImage: "arrow.down") { move(index, by: 1) }
                .disabled(index == steps.count - 1)
            Button("Remove step", systemImage: "trash", role: .destructive) {
                steps.remove(at: index)
            }
            .disabled(steps.count == 1)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.body)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Step \(index + 1) actions")
        // A list header capitalises its text, and the menu's items with it.
        .textCase(nil)
    }

    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard steps.indices.contains(index), steps.indices.contains(target) else { return }
        steps.swapAt(index, target)
    }

    /// Typing stops at the server's limit for the field.
    private func limited(_ text: Binding<String>, _ limit: Int) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { text.wrappedValue = ResearchRequest.clipped($0, to: limit) })
    }

    /// A step's field found by the step's id, so a removed step's field
    /// writes nowhere instead of to the wrong step.
    private func field(_ id: UUID, _ key: WritableKeyPath<EditedStep, String>, _ limit: Int) -> Binding<String> {
        Binding(
            get: { steps.first { $0.id == id }?[keyPath: key] ?? "" },
            set: { value in
                guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
                steps[index][keyPath: key] = ResearchRequest.clipped(value, to: limit)
            }
        )
    }

    private func save() {
        if app.chat.saveResearchPlanDraft(draft, runID: runID) {
            dismiss()
        } else {
            error = "The plan changed or was approved elsewhere, so this edit can't be kept."
        }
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

/// Over a research reply that ended: how it ended and how many sources it
/// gathered, as the web app heads it, opening what it searched and read.
struct ResearchOutcome: View {
    let run: ResearchRun
    @State private var showingActivity = false

    var body: some View {
        Button { showingActivity = true } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(run.status == "failed" ? Theme.destructive : Theme.primary)
                    .accessibilityHidden(true)
                Text(run.outcomeTitle).foregroundStyle(Theme.mutedForeground)
                    + Text("\u{2002}View activity").foregroundStyle(Theme.primary)
            }
            .font(.footnote)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, -14)
        .accessibilityHint("Shows what the research searched and read")
        .sheet(isPresented: $showingActivity) {
            ResearchActivitySheet(run: run)
        }
        .presentsOverChat(showingActivity)
    }

    private var icon: String {
        switch run.status {
        case "completed": return "checkmark.circle.fill"
        case "failed": return "exclamationmark.triangle.fill"
        default: return "stop.circle"
        }
    }
}

/// What a run searched and read, in order, as the web app's activity
/// panel: each search with the pages it found and each page it read, then
/// the documents and MCP results it drew on. It grows while the run goes.
struct ResearchActivitySheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let run: ResearchRun

    var body: some View {
        let run = app.chat.research.runs[self.run.id] ?? self.run
        let timeline = run.timeline
        NavigationStack {
            List {
                Section {
                    if let title = run.planTitle {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.foreground)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("\(run.statusTitle) · \(run.progressSummary(now: context.date))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.mutedForeground)
                    }
                    if timeline.isEmpty {
                        Text(run.isTerminal ? "Nothing was searched or read." : "Nothing searched or read yet.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
                ForEach(timeline) { entry in
                    Section {
                        actionRow(entry.action)
                        if entry.action.page == nil {
                            ForEach(entry.pages) { page in
                                pageRow(page)
                            }
                        }
                    }
                }
                if !run.documentSources.isEmpty {
                    sourcesSection("Documents", run.documentSources)
                }
                if !run.mcpSources.isEmpty {
                    sourcesSection("MCP sources", run.mcpSources)
                }
            }
            .navigationTitle("Research activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// A search shows its query; a read, its page, which it opens.
    @ViewBuilder
    private func actionRow(_ action: ResearchRun.Action) -> some View {
        let page = action.page
        let row = HStack(alignment: .top, spacing: 10) {
            Group {
                if action.status == "running" {
                    ProgressView().controlSize(.mini)
                } else if action.status == "failed" {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.destructive)
                } else {
                    Image(systemName: page == nil ? "magnifyingglass" : "doc.text").foregroundStyle(Theme.mutedForeground)
                }
            }
            .font(.footnote)
            .frame(width: 18)
            .padding(.top, 2)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(page.map { $0.title.isEmpty ? "Reading a page" : $0.title }
                     ?? (action.input.isEmpty ? action.title : action.input))
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                if let page {
                    Text(page.site)
                        .font(.caption)
                        .foregroundStyle(Theme.link)
                        .lineLimit(1)
                } else if !action.title.isEmpty, action.title != action.input {
                    Text(action.title)
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                }
                if action.status == "failed" {
                    Text("Failed")
                        .font(.caption)
                        .foregroundStyle(Theme.destructive)
                } else if action.status == "cancelled" {
                    Text("Stopped")
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
        }
        if let page {
            Link(destination: page.url) { row }
                .accessibilityHint("Opens the page")
        } else {
            row.accessibilityElement(children: .combine)
                .accessibilityValue(action.status == "running" ? "Searching" : "")
        }
    }

    private func pageRow(_ page: SourceLink) -> some View {
        Link(destination: page.url) {
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title.isEmpty ? page.site : page.title)
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(2)
                Text(page.site)
                    .font(.caption)
                    .foregroundStyle(Theme.link)
                    .lineLimit(1)
            }
            .padding(.leading, 28)
        }
        .accessibilityHint("Opens the page")
    }

    private func sourcesSection(_ title: String, _ sources: [KnowledgeSource]) -> some View {
        Section(title) {
            KnowledgeSourcesView(results: KnowledgeResults(sources: sources))
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }
    }
}
