// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Settings › Memory: the web app's Memory settings for personal memories.
/// The account's switch, what is remembered, and deleting it. Memories are
/// added by the model, or written in Full Studio.
struct MemorySettingsView: View {
    @Environment(AppModel.self) private var app

    @State private var memory: LearnedMemory?
    @State private var loadFailure: String?
    @State private var failure: String?
    @State private var isSaving = false
    @State private var confirmClear = false

    var body: some View {
        content
            .navigationTitle("Memory")
            .navigationBarTitleDisplayMode(.inline)
            .task { await load() }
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
                Button("Try again") { Task { await load() } }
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
                .disabled(isSaving)
            } footer: {
                Text("Use saved memories and remember useful details as you chat. Turning this off keeps your saved memories.")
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
                    Text("No personal memories yet. Ask the model to remember something when memory is on.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.mutedForeground)
                }
                ForEach(memory.entries) { entry in
                    Text(entry.value)
                        .textSelection(.enabled)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                save(["key": entry.key, "value": NSNull()]) { $0.entries.removeAll { $0.key == entry.key } }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .disabled(isSaving)
                        }
                }
            } header: {
                Text("Personal · all chats")
            } footer: {
                Text(footer(memory))
            }

            if !memory.entries.isEmpty {
                Section {
                    Button("Delete all memories", role: .destructive) {
                        confirmClear = true
                    }
                    .disabled(isSaving)
                }
            }
        }
        .alert("Delete all personal memories?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Delete memories", role: .destructive) {
                save(["clear": true]) { $0.entries = [] }
            }
        } message: {
            Text("This removes all saved memories from your personal memory. Your chats and custom instructions will stay. This can't be undone.")
        }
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

    private func load() async {
        loadFailure = nil
        do {
            memory = try await app.chat.learnedMemory()
        } catch is CancellationError {
        } catch {
            if ChatStore.isSessionError(error) {
                app.chat.report(error)
                return
            }
            // After a failed change the last memories read stay on screen.
            if memory == nil { loadFailure = Self.message(error) }
        }
    }

    /// Shows `change` at once, then sends `patch`; on failure the memories
    /// are read again, as the web app does.
    private func save(_ patch: [String: Any], change: (inout LearnedMemory) -> Void) {
        guard let current = memory, !isSaving else { return }
        isSaving = true
        failure = nil
        change(&memory!)
        Task {
            defer { isSaving = false }
            do {
                memory = try await app.chat.updateLearnedMemory(current, patch)
            } catch {
                memory = current
                if error is CancellationError { return }
                if ChatStore.isSessionError(error) {
                    app.chat.report(error)
                    return
                }
                failure = Self.message(error)
                await load()
                // The change may have been made with only its answer lost.
                if memory?.enabled != current.enabled { app.chat.accountMemoryChanges += 1 }
            }
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
