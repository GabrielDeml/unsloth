// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Prompts saved in Studio, to drop into the draft, save the draft as, or
/// edit. Prompt lists, import and export stay in the web app.
struct SavedPromptsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    /// The composer's text, offered as a new prompt.
    let draft: String
    let onPick: (String) -> Void

    @State private var prompts: [SavedPrompt]?
    @State private var failure: String?
    @State private var query = ""
    @State private var shownID: String?
    @State private var editing: PromptEdit?
    @State private var deleting: SavedPrompt?
    @State private var actionError: String?

    private var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var filtered: [SavedPrompt] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return prompts ?? [] }
        return (prompts ?? []).filter {
            $0.name.localizedCaseInsensitiveContains(needle) || $0.text.localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Saved prompts")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    if hasDraft {
                        ToolbarItem(placement: .primaryAction) {
                            saveDraftButton
                        }
                    }
                }
                .navigationDestination(item: $shownID) { id in
                    if let prompt = prompts?.first(where: { $0.id == id }) {
                        SavedPromptDetail(
                            prompt: prompt,
                            onInsert: { pick(prompt) },
                            onEdit: { editing = PromptEdit(original: prompt, text: prompt.text) },
                            onDelete: { deleting = prompt }
                        )
                    }
                }
        }
        .sheet(item: $editing) { edit in
            SavedPromptEditor(edit: edit, onSaved: apply)
        }
        .alert(
            "Delete “\(deleting?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { prompt in
            Button("Delete", role: .destructive) { Task { await delete(prompt) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It is removed from Studio everywhere, including the web app.")
        }
        .alert(
            "Couldn't delete the prompt",
            isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .task { await load() }
    }

    private var saveDraftButton: some View {
        Button("Save draft as prompt", systemImage: "square.and.arrow.down") {
            editing = PromptEdit(original: nil, text: draft)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let prompts {
            if prompts.isEmpty {
                ContentUnavailableView {
                    Label("No saved prompts", systemImage: "text.bubble")
                } description: {
                    Text(hasDraft
                        ? "Save the message you're writing to use it again in any chat."
                        : "Write a message, then save it here. Prompts saved in Full Studio show up too.")
                } actions: {
                    if hasDraft { saveDraftButton }
                }
            } else {
                List(filtered) { prompt in
                    row(prompt)
                }
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
                .overlay {
                    if filtered.isEmpty { ContentUnavailableView.search(text: query) }
                }
            }
        } else if let failure {
            ContentUnavailableView {
                Label("Couldn't load prompts", systemImage: "exclamationmark.bubble")
            } description: {
                Text(failure)
            } actions: {
                Button("Try again") { Task { await load() } }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ prompt: SavedPrompt) -> some View {
        HStack(spacing: 8) {
            Button {
                pick(prompt)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(prompt.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1)
                    if !prompt.firstLine.isEmpty {
                        Text(prompt.firstLine)
                            .font(.subheadline)
                            .foregroundStyle(Theme.mutedForeground)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                shownID = prompt.id
            } label: {
                Image(systemName: "info.circle")
                    .foregroundStyle(Theme.mutedForeground)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Show full prompt")
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleting = prompt
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                editing = PromptEdit(original: prompt, text: prompt.text)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(Theme.primary)
        }
        .contextMenu {
            Button("Insert", systemImage: "text.insert") { pick(prompt) }
            Button("Show full prompt", systemImage: "doc.plaintext") { shownID = prompt.id }
            Button("Edit", systemImage: "pencil") {
                editing = PromptEdit(original: prompt, text: prompt.text)
            }
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = prompt }
        }
    }

    private func pick(_ prompt: SavedPrompt) {
        onPick(prompt.text)
        dismiss()
    }

    /// The server lists prompts newest first, so a new one goes on top.
    private func apply(_ saved: SavedPrompt) {
        guard prompts != nil else {
            Task { await load() }
            return
        }
        if let index = prompts?.firstIndex(where: { $0.id == saved.id }) {
            prompts?[index] = saved
        } else {
            prompts?.insert(saved, at: 0)
        }
    }

    private func delete(_ prompt: SavedPrompt) async {
        do {
            try await app.chat.deletePrompt(prompt)
            if shownID == prompt.id { shownID = nil }
            prompts?.removeAll { $0.id == prompt.id }
        } catch is CancellationError {
        } catch {
            if ChatStore.isSessionError(error) {
                app.chat.report(error)
                dismiss()
                return
            }
            actionError = error.localizedDescription
        }
    }

    private func load() async {
        failure = nil
        do {
            prompts = try await app.chat.savedPrompts()
        } catch is CancellationError {
        } catch {
            if ChatStore.isSessionError(error) {
                app.chat.report(error)
                dismiss()
                return
            }
            failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// What the editor opens with: a prompt to change, or nil for a new one.
private struct PromptEdit: Identifiable {
    let id = UUID()
    var original: SavedPrompt?
    var text: String
}

/// A prompt's whole text, before it goes into the draft.
private struct SavedPromptDetail: View {
    let prompt: SavedPrompt
    let onInsert: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        ScrollView {
            Text(prompt.text)
                .font(.body)
                .foregroundStyle(Theme.foreground)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(prompt.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Insert", action: onInsert)
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
                    .tint(Theme.destructive)
                Spacer()
                Button("Edit", systemImage: "pencil", action: onEdit)
            }
        }
    }
}

/// Names and saves a prompt, new or changed, as the web app's prompt library does.
private struct SavedPromptEditor: View {
    let edit: PromptEdit
    let onSaved: (SavedPrompt) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var text: String
    @State private var saving = false
    @State private var error: String?
    @FocusState private var titleFocused: Bool

    init(edit: PromptEdit, onSaved: @escaping (SavedPrompt) -> Void) {
        self.edit = edit
        self.onSaved = onSaved
        _name = State(initialValue: edit.original?.name ?? "")
        _text = State(initialValue: edit.text)
    }

    private var changed: Bool { name != (edit.original?.name ?? "") || text != edit.text }

    private var canSave: Bool {
        !saving && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (edit.original == nil || changed)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                TextField("Title", text: $name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.foreground)
                    .focused($titleFocused)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                Divider()
                TextEditor(text: $text)
                    .font(.body)
                    .foregroundStyle(Theme.foreground)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(edit.original == nil ? "Save as prompt" : "Edit prompt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!canSave)
                }
            }
        }
        .interactiveDismissDisabled(changed || saving)
        .onAppear {
            if edit.original == nil { titleFocused = true }
        }
    }

    private func save() {
        saving = true
        error = nil
        Task {
            do {
                let saved = try await app.chat.savePrompt(name: name, text: text, replacing: edit.original)
                onSaved(saved)
                dismiss()
            } catch is CancellationError {
            } catch {
                if ChatStore.isSessionError(error) {
                    app.chat.report(error)
                    dismiss()
                } else {
                    self.error = "Couldn't save the prompt. \(error.localizedDescription)"
                }
            }
            saving = false
        }
    }
}
