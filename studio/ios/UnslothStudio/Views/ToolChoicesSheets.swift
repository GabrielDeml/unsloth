// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

// MARK: - MCP servers

/// The web app's MCP menu: the presets and the account's servers, each with
/// its switch. Servers are added and set up in the web app.
struct MCPServersSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var changes = ToolChoiceChanges()
    @State private var listRead = false
    /// Unsloth Decisions, while the server has it switched on.
    @State private var decisions: MCPPreset?

    var body: some View {
        let servers = app.chat.tools.mcpServers ?? []
        let managed = servers.filter(\.managed)
        let custom = MCPPreset.custom(in: servers)
        NavigationStack {
            Form {
                if let failure = changes.failure { ToolChoiceFailure(text: failure) }
                Section {
                    ForEach(MCPPreset.all + (decisions.map { [$0] } ?? [])) { preset in
                        let server = preset.server(in: servers)
                        ToolChoiceToggle(
                            changes: $changes, key: preset.id, title: preset.label ?? preset.name,
                            isOn: server?.isEnabled ?? false
                        ) { on in
                            try await app.chat.setMCPServer(server, preset: preset, on: on)
                        }
                    }
                } footer: {
                    Text("For every chat on this account, in the web app too. Add and edit servers in Full Studio.")
                }
                // Until the list is read again a preset added in the web app
                // since would be added a second time.
                .disabled(!listRead)
                if !managed.isEmpty {
                    Section {
                        ForEach(managed) { server in
                            ToolChoiceToggle(
                                changes: $changes, key: server.id, title: server.name, detail: server.problem,
                                isOn: server.isEnabled, canTurnOn: false
                            ) { on in
                                try await app.chat.setMCPServer(server, on: on)
                            }
                        }
                    } footer: {
                        Text("Set up in Full Studio, which switches them on.")
                    }
                }
                if !custom.isEmpty {
                    Section {
                        ForEach(custom) { server in
                            ToolChoiceToggle(
                                changes: $changes, key: server.id, title: server.name, detail: server.problem,
                                isOn: server.isEnabled
                            ) { on in
                                try await app.chat.setMCPServer(server, on: on)
                            }
                        }
                    }
                }
            }
            .navigationTitle("MCP servers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            async let decisionsURL = app.chat.decisionsMCPURL()
            await app.chat.refreshMCPServers()
            listRead = true
            decisions = await decisionsURL.map(MCPPreset.decisions(url:))
        }
    }
}

// MARK: - Skills

/// The web app's Skills menu: whether skills are offered to the model, and
/// each skill's switch. Skills are written in the web app.
struct SkillsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var changes = ToolChoiceChanges()

    var body: some View {
        let tools = app.chat.tools
        NavigationStack {
            Form {
                Section {
                    Toggle("Offer skills to the model", isOn: Binding(
                        get: { tools.skillsOn },
                        set: { tools.skillsSwitch = $0 }
                    ))
                } footer: {
                    Text("On this device. The model reads a switched-on skill when it needs it, or when a message mentions it with @.")
                }
                if let failure = changes.failure { ToolChoiceFailure(text: failure) }
                Section {
                    ForEach(tools.skills, id: \.name) { skill in
                        ToolChoiceToggle(
                            changes: $changes, key: skill.name, title: skill.name,
                            detail: skill.description.isEmpty ? nil : skill.description, isOn: skill.enabled
                        ) { on in
                            try await app.chat.setSkill(skill.name, enabled: on)
                        }
                    }
                } footer: {
                    Text("For every chat on this account, in the web app too. Write and edit skills in Full Studio.")
                }
            }
            .navigationTitle("Skills")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await app.chat.refreshSkills() }
    }
}

// MARK: - Shared

/// Switches waiting for the server, shown as switched until it answers.
private struct ToolChoiceChanges {
    var saving: [String: Bool] = [:]
    var failure: String?
}

/// A switch that saves through `change`; while it waits it shows the new
/// value and cannot be flipped again. `canTurnOn` false leaves it able only
/// to switch off.
private struct ToolChoiceToggle: View {
    // Not private, which would make the memberwise initializer private too.
    @Environment(AppModel.self) var app
    @Binding var changes: ToolChoiceChanges
    let key: String
    let title: String
    var detail: String?
    let isOn: Bool
    var canTurnOn = true
    let change: (Bool) async throws -> Void

    var body: some View {
        let pending = changes.saving[key]
        Toggle(isOn: Binding(get: { pending ?? isOn }, set: save)) {
            ToolChoiceLabel(title: title, detail: detail)
        }
        .disabled(pending != nil || (!isOn && !canTurnOn))
    }

    private func save(_ on: Bool) {
        changes.saving[key] = on
        changes.failure = nil
        Task {
            do {
                try await change(on)
            } catch is CancellationError {
            } catch where ChatStore.isSessionError(error) {
                app.chat.report(error)
            } catch {
                changes.failure = "Couldn't save. " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            changes.saving[key] = nil
        }
    }
}

private struct ToolChoiceLabel: View {
    let title: String
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(3)
            }
        }
    }
}

private struct ToolChoiceFailure: View {
    let text: String

    var body: some View {
        Section {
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
}
