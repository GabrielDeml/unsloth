// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Whether a reply thinks, and at which level: the one value the composer's
/// control shows and chat and Deep Research requests send.
struct ThinkingChoice: Equatable {
    var on: Bool
    /// For a model that takes a level.
    var effort: String?
}

extension ChatStore {
    /// Thinking for a reply with these settings, on the model in use. A saved
    /// level the model does not offer is clamped as the web app clamps it.
    func thinkingChoice(_ resolved: ResolvedChatSettings) -> ThinkingChoice? {
        guard let controls = reasoningControls else { return nil }
        var choice = ThinkingChoice(on: !controls.showsToggle || resolved.reasoningEnabled)
        guard !controls.levels.isEmpty else { return choice }
        let levels = controls.levels
        if let saved = resolved.reasoningEffort {
            // "none" is the Off stop where thinking can be turned off.
            if saved == "none", controls.showsToggle { choice.on = false }
            // The web app falls back to a local model's default only; a cloud
            // model's level moves to the nearest one it offers.
            choice.effort = CloudReasoningRules.clamp(
                saved, to: levels, modelDefault: cloudModel == nil ? controls.defaultLevel : nil
            )
        } else if let cloudModel, let reasoning = cloudModel.reasoning {
            choice.effort = CloudReasoningRules.clamp(
                CloudReasoningRules.startingEffort(reasoning, providerType: cloudModel.providerType, apiType: cloudModel.apiType),
                to: levels
            )
        } else {
            // A fresh load starts at the model's own default (`reasoningEffortOnLoad`).
            choice.effort = controls.defaultLevel.flatMap { levels.contains($0) ? $0 : nil }
                ?? CloudReasoningRules.clamp("medium", to: levels)
        }
        return choice
    }

    /// Thinking in the open chat, or in a new chat when none is open.
    var openChatThinking: ThinkingChoice? { thinkingChoice(openChatSettings) }

    /// A level, which also turns thinking on, or Off (nil), in one step.
    func chooseThinking(_ level: String?) {
        guard let level else {
            setThinking(false)
            return
        }
        if let thread = currentThread {
            var changes: [String: JSONValue] = [:]
            if level != chosenReasoningEffort { changes["reasoningEffort"] = .string(level) }
            if !thinkingEnabled { changes["reasoningEnabled"] = .bool(true) }
            if !changes.isEmpty { updateSettings(changes, ofThread: thread.id) }
        } else {
            settings.reasoningEffort = level
            settings.reasoningEnabled = true
        }
    }

    // MARK: A cloud model's controls

    /// The server's model catalog, read once.
    private static var cachedModelCatalog: JSONValue?

    /// Works out the thinking controls the model takes, as the web app does,
    /// and reads how much it writes at most where its provider lists it.
    /// Best effort: an older server without these endpoints still gets the
    /// per-provider tables.
    func loadReasoningOptions(for model: CloudModel) async {
        async let listed = try? api.send(
            "POST", "/api/providers/model-capabilities",
            body: ["provider_id": model.providerID, "provider_type": model.providerType],
            timeout: 30
        )
        async let served = modelCatalog()
        let (live, catalog) = await (listed, served)
        guard var updated = cloudModel, updated.id == model.id else { return }
        // OpenRouter's levels come from its own list; keep them until it answers.
        if live == nil, updated.providerType == "openrouter", updated.reasoning != nil { return }
        updated.reasoning = CloudReasoningRules.reasoning(
            providerType: updated.providerType, modelID: updated.modelID,
            baseURL: updated.baseURL, apiType: updated.apiType,
            customStyle: connections.first { $0.id == updated.providerID }?.reasoningStyle,
            live: live?.array ?? [], catalog: catalog ?? .null
        )
        if let entry = live?.array.first(where: { $0["id"].string == model.modelID }) {
            updated.maxOutputTokens = entry["max_output_tokens"].int.flatMap { $0 > 0 ? $0 : nil }
            let modalities = entry["input_modalities"].stringArray
            if !modalities.isEmpty { updated.supportsVision = modalities.contains("image") }
        }
        if updated != cloudModel { selectCloudModel(updated) }
    }

    private func modelCatalog() async -> JSONValue? {
        if let cached = Self.cachedModelCatalog { return cached }
        let fetched = try? await api.send("GET", "/api/providers/model-catalog", timeout: 30)
        if let fetched { Self.cachedModelCatalog = fetched }
        return fetched
    }
}
