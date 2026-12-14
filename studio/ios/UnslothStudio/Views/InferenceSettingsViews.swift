// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

// MARK: - Presets

/// The account's saved inference presets, made in Full Studio. Picking one
/// applies its values as the web app's preset menu does.
struct PresetSection: View {
    @Environment(AppModel.self) private var app
    /// The preset being applied, shown as chosen until the server answers.
    @State private var applying: String?
    @State private var failure: String?

    var body: some View {
        let chat = app.chat
        let presets = chat.chatPresets
        // Default alone leaves nothing to pick.
        if presets.count > 1 {
            let active = chat.activePreset
            Section {
                Picker("Preset", selection: Binding(
                    get: { applying ?? active.name },
                    set: { name in choose(presets.first { $0.name == name }) }
                )) {
                    ForEach(presets) { Text($0.name).tag($0.name) }
                }
                .disabled(applying != nil)
                if let failure { SettingsFailureText(text: failure) }
            } header: {
                Text("Preset")
            } footer: {
                Text(footer(modified: active.modified && applying == nil))
            }
        }
    }

    private func footer(modified: Bool) -> String {
        let applies = app.chat.currentThread == nil
            ? "Choosing one sets the sampling, response length, seed and system prompt for chats that don't set their own."
            : "Choosing one sets this chat's sampling, seed and system prompt, and the response length for every chat."
        return (modified ? "Changed since it was chosen. " : "") + applies + " Presets are made in Full Studio."
    }

    private func choose(_ preset: ChatPreset?) {
        guard let preset else { return }
        applying = preset.name
        failure = nil
        Task {
            defer { applying = nil }
            do {
                try await app.chat.applyPreset(preset)
            } catch {
                failure = settingsFailure(error, chat: app.chat, prefix: "Couldn't apply the preset. ")
            }
        }
    }
}

// MARK: - Fast mode

/// Anthropic's fast mode for the cloud model in use, saved with the
/// account as the web app saves it.
struct FastModeSection: View {
    @Environment(AppModel.self) private var app
    /// The value being saved, shown until the server answers.
    @State private var saving: Bool?
    @State private var failure: String?

    var body: some View {
        if let model = app.chat.cloudModel, model.offersFastMode {
            Section {
                Toggle("Fast mode", isOn: Binding(get: { saving ?? app.chat.fastModeEnabled }, set: save))
                    .disabled(saving != nil)
                if let failure { SettingsFailureText(text: failure) }
            } footer: {
                Text("Research preview. Up to 2.5 times faster output from \(model.title) at twice the standard price. Switching it invalidates the prompt cache.")
            }
        }
    }

    private func save(_ enabled: Bool) {
        saving = enabled
        failure = nil
        Task {
            defer { saving = nil }
            do {
                try await app.chat.setFastMode(enabled)
            } catch {
                failure = settingsFailure(error, chat: app.chat, prefix: "Couldn't save. ")
            }
        }
    }
}

// MARK: - Sampling saved for the model

/// The web app's "Save settings" and "Forget settings" for the local model
/// in use: the sampling values in use are saved on the server as the
/// model's own, for every chat that doesn't set its own.
struct ModelSamplingSection: View {
    @Environment(AppModel.self) private var app
    /// The model `saved` was read for, once read.
    @State private var readFor: String?
    @State private var saved: [SamplingKey: Double]?
    /// The model whose server has no saved sampling to offer.
    @State private var unavailableFor: String?
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        if let modelID = app.chat.samplingModelID, unavailableFor != modelID {
            let loaded = readFor == modelID
            let current = app.chat.samplingInUse(saved: loaded ? saved : nil)
            let unchanged = saved.map { ChatStore.sameSampling($0, current) } ?? false
            Section {
                if !loaded || !unchanged {
                    Button("Save for this model") { save(current, for: modelID) }
                        .disabled(!loaded || busy)
                }
                if loaded, saved != nil {
                    Button("Forget saved sampling", role: .destructive) { forget(for: modelID) }
                        .disabled(busy)
                }
                if let failure { SettingsFailureText(text: failure) }
            } header: {
                Text("This model")
            } footer: {
                Text(footer(loaded: loaded, unchanged: unchanged))
            }
            .task(id: modelID) { await read(modelID) }
        }
    }

    private func footer(loaded: Bool, unchanged: Bool) -> String {
        let use = "Chats that don't set their own sampling use the saved values with this model, on any device."
        guard loaded, saved != nil else { return "Saves the sampling values in use for this model. " + use }
        return (unchanged ? "Saved for this model. " : "Changed since saved for this model. ") + use
    }

    private func read(_ modelID: String) async {
        failure = nil
        do {
            let values = try await app.chat.savedModelSampling(modelID)
            guard app.chat.samplingModelID == modelID else { return }
            saved = values
            readFor = modelID
        } catch is CancellationError {
        } catch APIError.server(let status, _) where status == 404 || status == 405 {
            // An older server without saved sampling.
            unavailableFor = modelID
        } catch {
            failure = settingsFailure(error, chat: app.chat, prefix: "Couldn't read the saved sampling. ")
        }
    }

    private func save(_ values: [SamplingKey: Double], for modelID: String) {
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                let stored = try await app.chat.saveModelSampling(values, for: modelID)
                if readFor == modelID { saved = stored }
            } catch {
                failure = settingsFailure(error, chat: app.chat, prefix: "Couldn't save. ")
            }
        }
    }

    private func forget(for modelID: String) {
        busy = true
        failure = nil
        let forgotten = saved
        Task {
            defer { busy = false }
            do {
                try await app.chat.forgetModelSampling(forgotten, for: modelID)
                if readFor == modelID { saved = nil }
            } catch {
                failure = settingsFailure(error, chat: app.chat, prefix: "Couldn't forget the saved sampling. ")
            }
        }
    }
}

// MARK: - Failures

private struct SettingsFailureText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.destructive)
    }
}

/// A signed-out session goes to the app's usual handling instead.
@MainActor
private func settingsFailure(_ error: Error, chat: ChatStore, prefix: String) -> String? {
    if error is CancellationError { return nil }
    if ChatStore.isSessionError(error) {
        chat.report(error)
        return nil
    }
    return prefix + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
}
