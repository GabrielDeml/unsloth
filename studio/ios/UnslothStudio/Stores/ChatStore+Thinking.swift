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
        turnSearchOffForThinking()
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

    // MARK: Defaults and linked switches

    /// The loaded model, or a downloaded one on this device, is a small
    /// Qwen3.5 or Qwen3.6, which starts with thinking off unless the user
    /// chose otherwise, as in the web app.
    var modelStartsWithThinkingOff: Bool {
        let model = cloudModel.flatMap { $0.runsLlama ? $0.modelID : nil } ?? samplingModelID
        return model.map(Self.startsWithThinkingOff) ?? false
    }

    /// Qwen3.5 / Qwen3.6 models of 9B or smaller, by the size in their name
    /// (use-chat-model-runtime.ts). "Qwen3.5" alone names no size.
    nonisolated static func startsWithThinkingOff(_ modelID: String) -> Bool {
        let id = modelID.lowercased()
        guard id.contains("qwen3.5") || id.contains("qwen3.6"),
              let size = try? NSRegularExpression(pattern: #"(?:^|[-_.])(\d+\.?\d*)\s*([bm])(?:$|[-_.])"#)
        else { return false }
        // The last path segment that names a size; the trailing boundary stops "8bit".
        let segments = id.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments.reversed() {
            let text = String(segment)
            guard let match = size.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let number = Range(match.range(at: 1), in: text).flatMap({ Double(text[$0]) }),
                  let unit = Range(match.range(at: 2), in: text) else { continue }
            return (text[unit] == "m" ? number / 1000 : number) <= 9
        }
        return false
    }

    /// Kimi searches the web with thinking off, so there the two switches
    /// turn each other off, as in the web app.
    var searchExcludesThinking: Bool {
        guard let cloudModel else { return false }
        return CloudReasoningRules.kimiSearchExcludesThinking(providerType: cloudModel.providerType, modelID: cloudModel.modelID)
    }

    /// Before thinking is turned on: switches web search off where the
    /// model cannot do both.
    func turnSearchOffForThinking() {
        guard searchExcludesThinking, isToolOnHere(.webSearch) else { return }
        setTool(.webSearch, on: false)
        // Web search is out of sight in the Tools menu.
        showSearchThinkingNotice("Web search is off: Kimi can't search the web while it thinks.")
    }

    static let searchStopsThinkingNotice = "Thinking is off: Kimi can't think while it searches the web."

    func showSearchThinkingNotice(_ text: String) {
        noticeText = text
        banner = text
    }

    /// The web app's "Preserve thinking", one switch for the account: earlier
    /// replies' thinking stays in the prompt. `nil` where the model in use
    /// cannot keep it: a loaded model whose template has no such option, or
    /// a connection other than llama.cpp, vLLM or another Studio.
    var preservesThinking: Bool? {
        if let cloudModel {
            guard ["llama_cpp", "vllm", "unsloth_studio"].contains(cloudModel.providerType) else { return nil }
            return accountChatDefaults.preserveThinking ?? false
        }
        guard let status, status.hasModel, status.supportsPreserveThinking else { return nil }
        return accountChatDefaults.preserveThinking ?? status.preserveThinkingDefault
    }

    /// Saved for the account, as the web app saves it. Turning it on for a
    /// loaded model turns thinking on too.
    func setPreserveThinking(_ on: Bool) async {
        guard preservesThinking != on else { return }
        if on, cloudModel == nil, reasoningControls?.showsToggle == true { setThinking(true) }
        let session = self.session
        let previous = accountChatDefaults.preserveThinking
        accountChatDefaults.preserveThinking = on
        do {
            try await api.send("PUT", "/api/chat/settings", body: ["preserveThinking": on], timeout: 20)
        } catch {
            guard session == self.session else { return }
            accountChatDefaults.preserveThinking = previous
            report(error, prefix: "Couldn't change Preserve thinking. ")
        }
    }

    // MARK: A cloud model's controls

    /// The server's model catalog, read once per sign-in: another server may have another.
    private static var cachedModelCatalog: (session: UUID, catalog: JSONValue)?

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
        let session = self.session
        if let cached = Self.cachedModelCatalog, cached.session == session { return cached.catalog }
        let fetched = try? await api.send("GET", "/api/providers/model-catalog", timeout: 30)
        if let fetched, session == self.session { Self.cachedModelCatalog = (session, fetched) }
        return fetched
    }
}
