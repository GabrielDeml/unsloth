// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Prompts saved in Studio, to drop into the draft. They are created and
/// edited in the web app; here they are only picked.
struct SavedPromptsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let onPick: (String) -> Void

    @State private var prompts: [SavedPrompt]?
    @State private var failure: String?
    @State private var query = ""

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
                }
        }
        .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let prompts {
            if prompts.isEmpty {
                ContentUnavailableView {
                    Label("No saved prompts", systemImage: "text.bubble")
                } description: {
                    Text("Save prompts in Full Studio: tap + in the message box, then Saved prompts.")
                }
            } else {
                List(filtered) { prompt in
                    Button {
                        onPick(prompt.text)
                        dismiss()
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
