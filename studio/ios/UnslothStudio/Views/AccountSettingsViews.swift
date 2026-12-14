// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

// Settings that belong to the account rather than this device, with the web
// app's wording. Each shows only once the server has answered with it.

// MARK: - Global system prompt

struct GlobalSystemPromptSection: View {
    @Environment(AppModel.self) private var app
    /// `nil` while unedited, so a save from the web app shows here.
    @State private var draft: String?
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        if let saved = app.chat.accountSettings.globalPrompt {
            Section {
                TextField(
                    "For example: Answer in British English and keep replies short.",
                    text: Binding(get: { draft ?? saved }, set: { draft = $0; failure = nil }),
                    axis: .vertical
                )
                .lineLimit(3...8)
                .disabled(saving)
                .accessibilityLabel("Global system prompt")
                if let failure { FailureRow(text: failure) }
                Button(saving ? "Saving…" : "Save") { save() }
                    .disabled(saving || draft == nil || draft == saved)
            } header: {
                Text("Global system prompt")
            } footer: {
                Text("Applies to every chat and model, before each model's own system prompt. Save applies from the next message in every chat.")
            }
        }
    }

    private func save() {
        guard let text = draft else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await app.chat.saveGlobalPrompt(text)
            } catch {
                failure = failureText(error, chat: app.chat)
            }
            draft = nil
        }
    }
}

// MARK: - Custom instructions

/// The account's AGENTS.md, which every chat reads; the web app's Settings ›
/// Custom instructions. Read each time Settings opens.
struct CustomInstructionsSection: View {
    @Environment(AppModel.self) private var app
    /// `nil` while unedited.
    @State private var draft: String?
    /// The saved text the draft was started from.
    @State private var base = ""
    @State private var saving = false
    @State private var failure: String?
    /// The instructions changed elsewhere since the draft was started.
    @State private var conflict = false

    var body: some View {
        if let memory = app.chat.accountSettings.chatMemory {
            let text = draft ?? memory.text
            let bytes = ChatMemory.bytes(text)
            Section {
                Toggle("Use in chats", isOn: Binding(
                    get: { memory.enabled && !memory.lockedByEnvironment },
                    set: setEnabled
                ))
                .disabled(saving || memory.lockedByEnvironment)
                TextField(
                    "For example: I write Python and use uv. Keep answers short.",
                    text: Binding(get: { text }, set: { value in
                        if draft == nil { base = memory.text }
                        draft = value
                        failure = nil
                    }),
                    axis: .vertical
                )
                .lineLimit(4...12)
                .disabled(saving)
                .accessibilityLabel("Custom instructions")
                if conflict {
                    FailureRow(text: "Changed in the web app or on another device since you started. Save replaces that version with yours.")
                    Button("Discard my changes", role: .destructive) {
                        draft = nil
                        conflict = false
                        failure = nil
                    }
                    .disabled(saving)
                }
                if let failure { FailureRow(text: failure) }
                HStack {
                    Button(saving ? "Saving…" : "Save") { save(text) }
                        .buttonStyle(.borderless)
                        .disabled(saving || draft == nil || bytes > memory.maxBytes
                            || ChatMemory.normalized(text) == ChatMemory.normalized(memory.text))
                    Spacer()
                    Text(Self.size(bytes, of: memory.maxBytes))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(bytes > memory.maxBytes ? Theme.destructive : Theme.mutedForeground)
                }
            } header: {
                Text("Custom instructions")
            } footer: {
                Text(Self.footer(memory))
            }
        }
    }

    private func setEnabled(_ enabled: Bool) {
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await app.chat.setChatMemoryEnabled(enabled)
            } catch {
                failure = describe(error)
            }
        }
    }

    private func save(_ text: String) {
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                if try await app.chat.saveChatMemoryText(text, editedFrom: base) {
                    draft = nil
                    conflict = false
                } else {
                    // A second Save replaces the newer version, now that it was said.
                    base = app.chat.accountSettings.chatMemory?.text ?? base
                    conflict = true
                }
            } catch {
                failure = describe(error)
            }
        }
    }

    private func describe(_ error: Error) -> String? {
        if case APIError.server(403, _) = error {
            return "Couldn't save. The server doesn't let this account change custom instructions."
        }
        return failureText(error, chat: app.chat)
    }

    /// "1.2 / 32 KB", as the web app counts.
    private static func size(_ bytes: Int, of maxBytes: Int) -> String {
        let used = (Double(bytes) / 1024).formatted(.number.precision(.fractionLength(0...1)))
        return "\(used) / \(Int((Double(maxBytes) / 1024).rounded())) KB"
    }

    private static func footer(_ memory: ChatMemory) -> String {
        var text = memory.lockedByEnvironment
            ? "Turned off for this install by UNSLOTH_STUDIO_AGENTS_MD."
            : "Notes every chat reads, for every model, local or cloud. Chats in a project also read that project's AGENTS.md."
        if !memory.path.isEmpty { text += " Saved on the server to \(memory.path)." }
        return text
    }
}

// MARK: - Default approval mode

/// The mode new chats start with; the web app's Settings › Permissions.
struct DefaultPermissionSection: View {
    @Environment(AppModel.self) private var app
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        if let mode = app.chat.accountSettings.permissionMode {
            Section {
                Picker("Permissions", selection: Binding(get: { mode }, set: choose)) {
                    ForEach(ToolPermissionMode.allCases) { Text($0.title).tag($0.rawValue) }
                    // Kept as saved in the web app until another is picked.
                    if mode == "off" { Text("Run automatically").tag("off") }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(saving)
                if let failure { FailureRow(text: failure) }
            } header: {
                Text("Permissions")
            } footer: {
                Text("For new chats. " + Self.detail(mode))
            }
        }
    }

    private func choose(_ raw: String) {
        guard let mode = ToolPermissionMode(rawValue: raw) else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await app.chat.setDefaultPermissionMode(mode)
            } catch {
                failure = failureText(error, chat: app.chat)
            }
        }
    }

    private static func detail(_ mode: String) -> String {
        switch mode {
        case "ask":
            return "Asks before every tool call, including terminal and Python code, web searches, file edits and MCP tools. Tools run by an external provider are not paused."
        case "auto":
            return "Runs routine tool calls on its own and only asks when an action looks risky, such as reading credentials, escalating privileges or running destructive commands."
        default:
            return "Enabled MCP tools use the server’s permissions and can run without asking. Python and Terminal use the selected sandbox level. Risky calls to those tools still ask when OS isolation is unavailable or Sandbox Low is selected."
        }
    }
}

// MARK: - Deep Research

/// The web app's Deep Research limits, but for MCP search sources.
struct DeepResearchSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var saving = false
    @State private var failure: String?

    /// The web app's minutes for a limit turned on.
    private static let defaultTimeout = 15 * 60

    var body: some View {
        Form {
            if let limits = app.chat.accountSettings.research {
                if let failure {
                    Section { FailureRow(text: failure) }
                }
                timeSection(limits)
                DomainListSection(
                    title: "Allow only",
                    footer: "When set, research can access only these domains and their subdomains.",
                    domains: limits.allowedDomains,
                    disabled: saving
                ) { domains in save { $0.allowedDomains = domains } }
                DomainListSection(
                    title: "Always block",
                    footer: "These domains and their subdomains stay blocked. Blocking takes precedence.\n\nApplies from the next Deep Research run. MCP search sources are chosen in Full Studio.",
                    domains: limits.blockedDomains,
                    disabled: saving
                ) { domains in save { $0.blockedDomains = domains } }
            }
        }
        .navigationTitle("Deep research")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func timeSection(_ limits: ResearchLimits) -> some View {
        let minutes = (limits.modelTimeout + 59) / 60
        return Section {
            Toggle("No limit", isOn: Binding(
                get: { limits.modelTimeout == 0 },
                set: { off in save { $0.modelTimeout = off ? 0 : Self.defaultTimeout } }
            ))
            .disabled(saving)
            if limits.modelTimeout > 0 {
                LabeledContent("Minutes") {
                    TextField("Minutes", value: Binding(
                        get: { minutes },
                        set: { value in
                            // An untouched value keeps its seconds.
                            guard value != minutes else { return }
                            save {
                                $0.modelTimeout = value >= 1
                                    ? min(value, ResearchLimits.maxTimeout / 60) * 60 : Self.defaultTimeout
                            }
                        }
                    ), format: .number.grouping(.never))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .disabled(saving)
                }
            }
        } header: {
            Text("Time per model request")
        } footer: {
            Text(limits.modelTimeout == 0
                ? "No limit on a single model request. Slow models can continue while they keep producing output."
                : "Maximum time for each model request, so a run of many requests can take longer. Output stall safeguards stay active.")
        }
    }

    /// Shows `change` at once and saves it; a refused one goes back.
    private func save(_ change: (inout ResearchLimits) -> Void) {
        guard var limits = app.chat.accountSettings.research, !saving else { return }
        change(&limits)
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await app.chat.saveResearchLimits(limits)
            } catch {
                failure = failureText(error, chat: app.chat)
            }
        }
    }
}

/// A list of domains: swipe one to remove it, type one to add it.
private struct DomainListSection: View {
    let title: String
    let footer: String
    let domains: [String]
    let disabled: Bool
    let change: ([String]) -> Void

    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        Section {
            ForEach(domains, id: \.self) { Text($0) }
                .onDelete { offsets in
                    var kept = domains
                    kept.remove(atOffsets: offsets)
                    change(kept)
                }
                .deleteDisabled(disabled)
            TextField(domains.isEmpty ? "example.com" : "Add another domain", text: $draft)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(add)
                .onChange(of: draft) { error = nil }
                .disabled(disabled)
                .accessibilityLabel(title)
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.destructive)
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer)
        }
    }

    private func add() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let domain = ResearchLimits.domain(draft) else {
            error = "Enter a domain without a port, such as arxiv.org."
            return
        }
        if !domains.contains(domain) {
            guard domains.count < ResearchLimits.maxDomains else {
                error = "You can add up to \(ResearchLimits.maxDomains) domains to each list."
                return
            }
            change(domains + [domain])
        }
        draft = ""
    }
}

// MARK: - Shared

private struct FailureRow: View {
    let text: String

    var body: some View {
        Label {
            Text(text)
                .font(.subheadline)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.destructive)
                .accessibilityHidden(true)
        }
    }
}

/// What a failed save says in place; `nil` when the app shell handles it.
@MainActor
private func failureText(_ error: Error, chat: ChatStore) -> String? {
    if error is CancellationError { return nil }
    if ChatStore.isSessionError(error) {
        chat.report(error)
        return nil
    }
    return "Couldn't save. " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
}
