// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

// MARK: - Saved presets

/// An inference preset the account keeps (`customPresets` in the chat
/// settings), or the built-in Default, listed and applied as the web app
/// does. Presets are made and deleted in the web app.
struct ChatPreset: Identifiable, Equatable {
    let name: String
    /// The values a preset sets (`getPresetOwnedParams`), over the web
    /// app's defaults.
    let params: [String: JSONValue]

    var id: String { name }
    var isBuiltIn: Bool { name == Self.defaultName }

    static let defaultName = "Default"

    /// The web app's `DEFAULT_INFERENCE_PARAMS`, for the keys a preset sets.
    static let defaults: [String: JSONValue] = [
        "temperature": .number(0.6),
        "topP": .number(0.95),
        "topK": .number(20),
        "minP": .number(0.01),
        "minPMode": .string("server-default"),
        "repetitionPenalty": .number(1),
        "presencePenalty": .number(0),
        "maxTokens": .number(8192),
        "systemPrompt": .string(""),
        "systemVariables": .string(""),
        "seed": .null,
    ]

    /// The keys an open chat keeps for itself; the rest stay with the account.
    static let chatKeys: Set<String> = [
        "temperature", "topP", "topK", "minP", "minPMode", "repetitionPenalty",
        "presencePenalty", "seed", "systemPrompt", "systemVariables",
    ]

    static let minPModes: Set<String> = ["server-default", "custom"]

    private static let numberKeys: Set<String> = [
        "temperature", "topP", "topK", "minP", "repetitionPenalty", "presencePenalty", "maxTokens",
    ]

    /// Default, then the account's presets, named as the web app names
    /// them: trimmed, and a repeated name numbered.
    static func list(in settings: JSONValue) -> [ChatPreset] {
        var presets = [ChatPreset(name: defaultName, params: defaults)]
        var used: Set<String> = [defaultName]
        for item in settings["customPresets"].array {
            guard let trimmed = item["name"].string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { continue }
            var name = trimmed
            if used.contains(name) {
                var suffix = 1
                while used.contains("\(trimmed) \(suffix)") { suffix += 1 }
                name = "\(trimmed) \(suffix)"
            }
            used.insert(name)
            let saved = readParams(item["params"])
            presets.append(ChatPreset(name: name, params: defaults.merging(saved) { _, saved in saved }))
        }
        return presets
    }

    /// The preset the account has picked, and whether its values were
    /// changed since; a picked preset that no longer exists is Default.
    static func active(in settings: JSONValue, among presets: [ChatPreset]) -> (name: String, modified: Bool) {
        let name = settings["activePreset"].string ?? defaultName
        guard presets.contains(where: { $0.name == name }) else { return (defaultName, false) }
        return (name, settings["activePresetSource"].string == "modified")
    }

    /// The saved values the web app accepts, with a min-p saved without a
    /// mode counted as chosen. Sampling values outside a chat's ranges are
    /// left out: the server refuses a chat's whole settings write for one.
    private static func readParams(_ params: JSONValue) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for (key, value) in params.object ?? [:] {
            switch value {
            case .number(let number) where numberKeys.contains(key) && number.isFinite:
                if let sampling = SamplingKey(rawValue: key) {
                    guard sampling.bounds.contains(number), sampling != .topK || number.rounded() == number else { continue }
                }
                values[key] = value
            case .number(let seed) where key == "seed":
                if seed.rounded() == seed, (0...Double(SamplingKey.seedRange.upperBound)).contains(seed) {
                    values[key] = value
                }
            case .null where key == "seed":
                values[key] = value
            case .string(let mode) where key == "minPMode":
                if minPModes.contains(mode) { values[key] = value }
            case .string where key == "systemPrompt" || key == "systemVariables":
                values[key] = value
            default:
                break
            }
        }
        if values["minPMode"] == nil, values["minP"] != nil { values["minPMode"] = .string("custom") }
        return values
    }
}

// MARK: - What a cloud model takes

/// Sampling values and fast mode for a cloud model, by the web app's
/// per-provider rules (`getProviderCapabilities`, `providerSupportsFastMode`
/// in `provider-capabilities.ts`).
extension CloudModel {
    /// Whether a reply through this model sends `key`.
    func takesSampling(_ key: SamplingKey) -> Bool {
        acceptedSampling.contains(key)
    }

    private var acceptedSampling: Set<SamplingKey> {
        let model = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compatible: Set<SamplingKey> = [.temperature, .topP, .presencePenalty]
        if providerType == "custom", apiType == "responses" {
            // Azure deployment names may hide the model.
            if usesOpenAIHostedResponses,
               Self.isAzure(baseURL) || (!Self.matches(model, #"-chat(?:-latest)?$"#)
                   && Self.matches(model, #"^(?:gpt-5(?:[.-]|$)|gpt-4\.5(?:[.-]|$)|o\d+(?:[.-]|$)|codex-mini(?:[.-]|$)|gpt-6-astra(?:[.-]|$))"#)) {
                return []
            }
            // The Responses translator drops presence_penalty.
            return [.temperature, .topP]
        }
        if providerType == "anthropic",
           Self.matches(model, #"^claude-(?:mythos-preview(?:-|$)|[a-z]+-(?:[5-9]|\d{2,})(?:[-.]|$)|opus-4[-.](?:0?[7-9]|[1-9]\d)(?:[-.]|$))"#) {
            return []
        }
        if providerType == "gemini",
           Self.matches(model, #"^gemini-(?:3(?:\.(?:[6-9]|\d{2,}))?-flash|3(?:\.\d+)?-flash-lite|(?:[4-9]|\d{2,})(?:\.\d+)?)(?:-|$)"#) {
            return [.temperature, .topP, .topK]
        }
        if providerType == "kimi", Self.matches(model, #"^kimi-k3(?:$|[.-])"#) { return [] }
        switch providerType {
        case "github_copilot", "openai_codex", "openai", "minimax": return []
        case "anthropic": return [.temperature, .topK]
        case "gemini": return [.temperature, .topP, .topK, .presencePenalty]
        case "kimi": return [.presencePenalty]
        case "deepseek", "zai": return [.temperature, .topP]
        case "openrouter", "vllm", "llama_cpp": return Set(SamplingKey.allCases)
        case OnDeviceModels.providerType:
            return runsLlama ? Set(SamplingKey.allCases) : [.temperature, .topP]
        default: return compatible
        }
    }

    /// Anthropic's fast mode, on the models that have it.
    var offersFastMode: Bool {
        guard providerType == "anthropic" else { return false }
        return ["claude-opus-5", "claude-opus-4-8"].contains { modelID == $0 || modelID.hasPrefix($0 + "-") }
    }

    /// The ids the server's model catalog may list this model under, as the
    /// web app looks it up (`lookupCandidates`).
    var catalogIDs: [String] {
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return [] }
        var ids = [id]
        if providerType == "openrouter" {
            let bare = id.hasPrefix("~") ? String(id.dropFirst()) : id
            let base = bare.firstIndex(of: ":").flatMap { $0 > bare.startIndex ? String(bare[..<$0]) : nil }
            if bare != id {
                if let base { ids.append("~" + base) }
                ids.append(bare)
            }
            if let base { ids.append(base) }
        }
        if providerType == "ollama", let tag = id.firstIndex(of: ":"), tag > id.startIndex {
            ids.append(String(id[..<tag]))
        }
        return ids
    }

    /// The catalog namespace for this provider; Codex serves OpenAI's models.
    var catalogNamespace: String {
        let type = providerType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["openai_codex": "openai", "qwencloud": "qwen"][type] ?? type
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isAzure(_ baseURL: String?) -> Bool {
        guard let baseURL, let host = URLComponents(string: baseURL)?.host?.lowercased() else { return false }
        return host.hasSuffix(".openai.azure.com") || host.hasSuffix(".services.ai.azure.com")
    }
}
