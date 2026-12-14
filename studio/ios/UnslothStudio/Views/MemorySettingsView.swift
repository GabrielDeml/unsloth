// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Settings › Memory: the web app's Memory settings. The account's switch,
/// and the personal or a project's memories: adding, editing and deleting
/// them. The model adds memories too.
struct MemorySettingsView: View {
    @Environment(AppModel.self) private var app

    @State private var memory: LearnedMemory?
    /// The project `memory` belongs to; empty for the personal memories.
    @State private var projectID = ""
    /// The memories being read after another choice in "Memories for".
    @State private var switchingTo: String?
    @State private var loadFailure: String?
    @State private var failure: String?
    @State private var isSaving = false
    @State private var confirmClear = false
    @State private var draft: MemoryDraft?
    /// The open chat's own memories, when it has any to show.
    @State private var fromThisChat: ChatMemoryContext?

    /// Opens on the memories of `projectID`, or the personal ones.
    init(projectID: String = "") {
        _projectID = State(initialValue: projectID)
    }

    private var busy: Bool { isSaving || switchingTo != nil }
    private var projects: [ChatProject] { app.chat.projects }

    var body: some View {
        content
            .navigationTitle("Memory")
            .navigationBarTitleDisplayMode(.inline)
            .task { await load(projectID) }
    }

    @ViewBuilder
    private var content: some View {
        if let memory {
            form(memory)
        } else if let loadFailure {
            ContentUnavailableView {
                Label("Couldn't load memory", systemImage: "brain")
            } description: {
                Text(loadFailure)
            } actions: {
                Button("Try again") { Task { await load(projectID) } }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func form(_ memory: LearnedMemory) -> some View {
        Form {
            Section {
                Toggle("Use memory", isOn: Binding(
                    get: { memory.enabled },
                    set: { on in save(["enabled": on]) { $0.enabled = on } }
                ))
                .disabled(busy)
            } footer: {
                Text("Use saved memories and remember useful details as you chat. Turning this off keeps your saved memories.")
            }

            if !projects.isEmpty {
                let shown = switchingTo ?? projectID
                Section {
                    Picker("Memories for", selection: Binding(get: { shown }, set: switchScope)) {
                        Text("Personal · all chats").tag("")
                        Section("Projects") {
                            ForEach(projects) { Text($0.name).tag($0.id) }
                        }
                    }
                    .disabled(isSaving)
                } footer: {
                    Text(shown.isEmpty
                        ? "Used in every chat, project chats included. Good for preferences like answer style or the tools you use."
                        : "Used only in this project's chats, along with your personal memories. Good for its stack, conventions and decisions.")
                }
            }

            if let failure {
                Section {
                    Label {
                        Text(failure)
                            .font(.subheadline)
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(Theme.destructive)
                            .accessibilityHidden(true)
                    }
                }
            }

            Section {
                if memory.entries.isEmpty {
                    Text(emptyText)
                        .font(.subheadline)
                        .foregroundStyle(Theme.mutedForeground)
                }
                ForEach(memory.entries) { entry in
                    Button {
                        draft = MemoryDraft(key: entry.key, value: entry.value, isNew: false)
                    } label: {
                        Text(entry.value)
                            .foregroundStyle(Theme.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(busy)
                    .accessibilityHint("Edits this memory.")
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            save(["key": entry.key, "value": NSNull()]) { $0.entries.removeAll { $0.key == entry.key } }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .disabled(busy)
                    }
                }
                Button {
                    draft = MemoryDraft(key: ChatStore.newMemoryKey(), value: "", isNew: true)
                } label: {
                    Label("Add memory", systemImage: "plus")
                }
                .disabled(busy)
            } header: {
                Text(projectID.isEmpty ? "Personal · all chats" : projects.first { $0.id == projectID }?.name ?? "Project")
            } footer: {
                Text(footer(memory))
            }

            if let fromThisChat, fromThisChat.enabled, !fromThisChat.savedHere.isEmpty || fromThisChat.omitted > 0 {
                chatSection(fromThisChat)
            }

            if !memory.entries.isEmpty {
                Section {
                    Button("Delete all memories", role: .destructive) {
                        confirmClear = true
                    }
                    .disabled(busy)
                }
            }
        }
        .alert("Delete all \(projectID.isEmpty ? "personal" : "project") memories?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Delete memories", role: .destructive) {
                save(["clear": true]) { $0.entries = [] }
            }
        } message: {
            Text("This removes all saved memories \(projectID.isEmpty ? "from your personal memory" : "for this project"). Your chats and custom instructions will stay. This can't be undone.")
        }
        // Read again after each change, which may remove one of them.
        .task(id: memory) { fromThisChat = await app.chat.openChatMemoryContext() }
        .sheet(item: $draft) { draft in
            MemoryDraftSheet(
                draft: draft,
                placeholder: projectID.isEmpty
                    ? "e.g. I prefer concise answers with code examples."
                    : "e.g. This project uses FastAPI and pytest."
            ) { await save(draft, value: $0) }
        }
    }

    /// The memories saved from the open chat, as the web app's "Memory in
    /// this chat" lists them, and how many the chat's context leaves out.
    private func chatSection(_ context: ChatMemoryContext) -> some View {
        Section {
            if context.savedHere.isEmpty {
                Text("No current memories were last saved by this chat.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mutedForeground)
            }
            ForEach(context.savedHere) { fact in
                VStack(alignment: .leading, spacing: 2) {
                    Text(fact.scope == "project" ? "Project" : "Personal")
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                    Text(fact.value)
                        .textSelection(.enabled)
                }
            }
        } header: {
            Text("From this chat")
        } footer: {
            if context.omitted > 0 {
                Text("\(context.omitted) \(context.omitted == 1 ? "memory is" : "memories are") left out of this chat because of its context limit.")
            }
        }
    }

    private var emptyText: String {
        var text = projectID.isEmpty
            ? "No personal memories yet. Add one below, or ask the model to remember something when memory is on."
            : "No memories for this project yet. Add one below, or ask the model to remember something in one of this project's chats."
        if !projects.isEmpty {
            text += " The model picks where to save: preferences go to personal, project details to the project."
        }
        return text
    }

    private func footer(_ memory: LearnedMemory) -> String {
        let count = memory.entries.count
        var parts: [String] = []
        if count > 0 {
            var usage = "\(count) \(count == 1 ? "memory" : "memories")"
            if memory.maxBytes > 0 {
                usage += " · \(Int((Double(memory.usedBytes) / Double(memory.maxBytes) * 100).rounded()))% full"
            }
            parts.append(usage + ".")
        }
        if !memory.enabled { parts.append("Memory is off. Turn it on to use these in your chats.") }
        parts.append("Deleting a chat doesn't delete its saved memories.")
        return parts.joined(separator: " ")
    }

    /// Reads the memories of `scope`, a project ID or empty for personal.
    private func load(_ scope: String) async {
        loadFailure = nil
        do {
            let read = try await app.chat.learnedMemory(projectID: scope)
            // Another choice was made in "Memories for" meanwhile.
            guard scope == (switchingTo ?? projectID) else { return }
            memory = read
            projectID = scope
        } catch is CancellationError {
        } catch {
            if ChatStore.isSessionError(error) {
                app.chat.report(error)
                return
            }
            // After a failed change or switch the last memories read stay on screen.
            if memory == nil {
                loadFailure = Self.message(error)
            } else if scope == switchingTo {
                failure = Self.message(error)
            }
        }
    }

    private func switchScope(to scope: String) {
        guard scope != (switchingTo ?? projectID) else { return }
        switchingTo = scope
        failure = nil
        Task {
            await load(scope)
            if switchingTo == scope { switchingTo = nil }
        }
    }

    /// Shows `change` at once, then sends `patch`.
    private func save(_ patch: [String: Any], change: (inout LearnedMemory) -> Void) {
        guard let current = memory, !busy else { return }
        isSaving = true
        failure = nil
        change(&memory!)
        Task { failure = await send(patch, from: current) }
    }

    /// Saves a memory typed in the sheet; returns why it was refused.
    private func save(_ draft: MemoryDraft, value: String) async -> String? {
        guard let current = memory else { return nil }
        isSaving = true
        failure = nil
        return await send(["key": draft.key, "value": value], from: current)
    }

    /// Sends `patch` against `current`. On failure the memories are read
    /// again, as the web app does, and the reason is returned.
    private func send(_ patch: [String: Any], from current: LearnedMemory) async -> String? {
        defer { isSaving = false }
        do {
            memory = try await app.chat.updateLearnedMemory(current, patch, projectID: projectID)
            return nil
        } catch {
            memory = current
            if error is CancellationError { return nil }
            if ChatStore.isSessionError(error) {
                app.chat.report(error)
                return nil
            }
            await load(projectID)
            // The change may have been made with only its answer lost.
            if memory?.enabled != current.enabled { app.chat.accountMemoryChanges += 1 }
            return Self.message(error)
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// A memory being added or edited, under the key it is saved at.
struct MemoryDraft: Identifiable {
    let key: String
    let value: String
    let isNew: Bool
    var id: String { key }
}

/// Adds or edits one memory, as the web app's memory field does. A refused
/// save keeps the text and says why.
private struct MemoryDraftSheet: View {
    let draft: MemoryDraft
    let placeholder: String
    /// Returns why the memory was refused, `nil` once it is saved.
    let save: (String) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var failure: String?
    @State private var saving = false
    @FocusState private var focused: Bool

    init(draft: MemoryDraft, placeholder: String, save: @escaping (String) async -> String?) {
        self.draft = draft
        self.placeholder = placeholder
        self.save = save
        _text = State(initialValue: draft.value)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.destructive)
                }
                TextField(placeholder, text: $text, axis: .vertical)
                    .lineLimit(3...)
                    .focused($focused)
                    .disabled(saving)
            }
            .navigationTitle(draft.isNew ? "Add memory" : "Edit memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        saving = true
                        failure = nil
                        Task {
                            failure = await save(text)
                            saving = false
                            if failure == nil { dismiss() }
                        }
                    }
                    .disabled(saving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(saving || text != draft.value)
        .onAppear { focused = true }
    }
}
