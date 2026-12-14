// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The account's saved presets, fast mode and a cloud model's context
/// window, as the web app keeps them.
extension ChatStore {
    // MARK: Presets

    /// Default and the account's saved presets; just Default until the
    /// account's settings are read.
    var chatPresets: [ChatPreset] { ChatPreset.list(in: accountChatDefaults.settings) }

    var activePreset: (name: String, modified: Bool) {
        ChatPreset.active(in: accountChatDefaults.settings, among: chatPresets)
    }

    /// Applies a preset as the web app's preset menu does. With a chat open
    /// its sampling, seed and system prompt become the chat's own and only
    /// its response length goes to the account; otherwise all of it does.
    /// What the model in use remembers for those keys, and this device's
    /// own values for them, are dropped so the preset's apply.
    func applyPreset(_ preset: ChatPreset) async throws {
        let session = self.session
        let thread = currentThread
        var values = preset.params
        if preset.isBuiltIn {
            values["minPMode"] = .string(cloudModel?.providerType == "vllm" ? "server-default" : currentMinPMode)
        }
        let accountValues = thread == nil ? values : values.filter { !ChatPreset.chatKeys.contains($0.key) }
        var json = try await api.send("PUT", "/api/chat/settings", body: [
            "inferenceParams": accountValues.mapValues(\.any),
            "activePreset": preset.name,
            "activePresetSource": preset.isBuiltIn ? "builtin-default" : "custom",
        ], timeout: 20)
        guard session == self.session else { return }

        if accountChatDefaults.settings["rememberParamsPerModel"].bool != false, let record = modelRecord {
            var ids = [record.id]
            // The web app files a model under its repo id, without the quantization.
            if let variant = record.variant, record.id.lowercased().hasSuffix(":" + variant.lowercased()) {
                ids.append(String(record.id.dropLast(variant.count + 1)))
            }
            let keys = Array(accountValues.keys)
            let forget = Dictionary(uniqueKeysWithValues: ids.map { ($0, keys) })
            // Best effort: a server without it keeps the model's values.
            if let answer = try? await api.send("PUT", "/api/chat/settings", body: ["forgetInferenceParamsByModel": forget], timeout: 20) {
                json = answer
            }
            guard session == self.session else { return }
        }
        accountChatDefaults = AccountChatDefaults(json: json["settings"])

        settings.maxTokens = nil
        if let thread {
            var changes = values.filter { ChatPreset.chatKeys.contains($0.key) }
            // A saved preset holds every value in the chat; Default hands them to the model.
            for key in SamplingKey.allCases {
                if let marker = key.editedMarker { changes[marker] = .bool(!preset.isBuiltIn) }
            }
            updateSettings(changes, ofThread: thread.id)
        } else {
            settings.systemPrompt = ""
            settings.temperature = nil
            settings.advancedSampling = [:]
            settings.seed = nil
        }
    }

    /// The min-p mode in use, which Default keeps (`effectiveMinPMode`).
    private var currentMinPMode: String {
        if let mode = currentThread?.settings?.values["minPMode"]?.string, ChatPreset.minPModes.contains(mode) {
            return mode
        }
        let params = accountChatDefaults.settings["inferenceParams"]
        if let mode = params["minPMode"].string, ChatPreset.minPModes.contains(mode) { return mode }
        if case .number = params["minP"] { return "custom" }
        return "server-default"
    }

    // MARK: Fast mode

    var fastModeEnabled: Bool { openChatSettings.fastMode }

    /// Saved with the account and, when the web app remembers settings per
    /// model, with the model in use, as the web app saves it.
    func setFastMode(_ enabled: Bool) async throws {
        let session = self.session
        var body: [String: Any] = ["inferenceParams": ["fastMode": enabled]]
        if accountChatDefaults.settings["rememberParamsPerModel"].bool != false, let record = modelRecord {
            body["inferenceParamsByModel"] = [record.id: ["fastMode": enabled]]
        }
        let json = try await api.send("PUT", "/api/chat/settings", body: body, timeout: 20)
        guard session == self.session else { return }
        accountChatDefaults = AccountChatDefaults(json: json["settings"])
    }

    // MARK: A cloud model's context window

    /// Windows already looked up in the server's model catalog, by model;
    /// `nil` where the catalog has none.
    private static var catalogWindows: [String: Int?] = [:]

    /// Reads the cloud model's context window from the server's model
    /// catalog, as the web app does, so its context usage can be shown.
    /// Without an answer the usage stays hidden.
    func loadCloudContextWindow() async {
        guard let model = cloudModel, model.contextWindow == nil else { return }
        let window: Int?
        if let known = Self.catalogWindows[model.id] {
            window = known
        } else {
            guard let json = try? await api.send("GET", "/api/providers/model-catalog", timeout: 30) else { return }
            let models = json["providers"][model.catalogNamespace]
            window = model.catalogIDs.lazy.compactMap { models[$0]["context"].int }.first { $0 > 0 }
            Self.catalogWindows[model.id] = window
        }
        guard let window, var current = cloudModel, current.id == model.id, current.contextWindow == nil else { return }
        current.contextWindow = window
        selectCloudModel(current)
    }
}
