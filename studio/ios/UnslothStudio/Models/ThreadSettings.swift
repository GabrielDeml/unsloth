// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

// MARK: - A chat's own settings

/// The settings a chat keeps for itself (`settings` on a thread): system
/// prompt, sampling values and thinking. The web app writes them when a chat
/// is created or tuned, and reapplies them when the chat is opened again.
/// Keys the chat never stored are absent; `seed: null` is a stored value
/// meaning "draw a fresh seed".
struct ThreadSettings: Equatable {
    private(set) var values: [String: JSONValue]

    init(values: [String: JSONValue] = [:]) {
        self.values = values
    }

    init?(json: JSONValue) {
        guard let object = json.object else { return nil }
        values = object
    }

    var isEmpty: Bool { values.isEmpty }

    var systemPrompt: String? { values["systemPrompt"]?.string }
    var systemVariables: String? { values["systemVariables"]?.string }
    var reasoningEnabled: Bool? { values["reasoningEnabled"]?.bool }
    var reasoningEffort: String? { values["reasoningEffort"]?.string }
    /// How the chat's tool calls are approved, when the chat keeps its own mode.
    var permissionMode: ToolPermissionMode? { values["permissionMode"]?.string.map(ToolPermissionMode.init(webMode:)) }
    /// Whether the chat keeps one of the Tools menu's switches on, when it keeps its own choice.
    func tool(_ tool: ToolSwitch) -> Bool? { values[tool.rawValue]?.bool }

    mutating func merge(_ changes: [String: JSONValue]) {
        values.merge(changes) { _, new in new }
    }

    /// The chat's say on one sampling value. Keys with an "edited" marker
    /// belong to the chat only while the marker is true: a false marker
    /// means the stored number was the model's recommendation, so the
    /// model's own value applies. Snapshots written before markers existed
    /// count a stored number as the chat's.
    func sampling(_ key: SamplingKey) -> ChatOverride<Double> {
        if let marker = key.editedMarker, values[marker]?.bool == false { return .useDefault }
        if key == .minP, values["minPMode"]?.string == "server-default" { return .useDefault }
        guard let value = values[key.rawValue] else { return .inherit }
        guard let number = value.double, key.bounds.contains(number) else { return .inherit }
        return .value(number)
    }

    /// A stored `null` seed is the chat asking for a fresh one each time.
    var seed: ChatOverride<Int> {
        guard let value = values["seed"] else { return .inherit }
        if value.isNull { return .useDefault }
        guard let number = value.int, SamplingKey.seedRange.contains(number) else { return .inherit }
        return .value(number)
    }
}

/// What one layer of settings says about a value.
enum ChatOverride<Value: Equatable>: Equatable {
    /// Not set here: the next layer decides.
    case inherit
    /// Explicitly left to the model (or, for the seed, drawn fresh).
    case useDefault
    case value(Value)
}

/// Sampling values a chat can carry, with the web app's names and bounds
/// (the server rejects a whole settings write when one value is out of range).
enum SamplingKey: String, CaseIterable {
    case temperature, topP, topK, minP, repetitionPenalty, presencePenalty

    /// Request field on `/v1/chat/completions`.
    var requestField: String {
        switch self {
        case .temperature: return "temperature"
        case .topP: return "top_p"
        case .topK: return "top_k"
        case .minP: return "min_p"
        case .repetitionPenalty: return "repetition_penalty"
        case .presencePenalty: return "presence_penalty"
        }
    }

    /// Recommended values carry a marker saying whether the user chose them.
    var editedMarker: String? {
        switch self {
        case .temperature: return "temperatureEdited"
        case .topP: return "topPEdited"
        case .topK: return "topKEdited"
        case .minP: return "minPEdited"
        case .presencePenalty: return "presencePenaltyEdited"
        case .repetitionPenalty: return nil
        }
    }

    var bounds: ClosedRange<Double> {
        switch self {
        case .temperature: return 0...2
        case .topP, .minP: return 0...1
        case .topK: return -1...100
        case .repetitionPenalty: return 1...2
        case .presencePenalty: return 0...2
        }
    }

    static let seedRange = 0...4_294_967_294

    /// Effort levels a chat's settings accept.
    static let storableEfforts: Set<String> = ["none", "minimal", "low", "medium", "high", "max", "xhigh"]
}

// MARK: - Account defaults

/// The chat defaults saved with the account (`GET /api/chat/settings`),
/// shared by every browser signed in to the server. A recommended sampling
/// value counts only when the user chose it: under the built-in preset the
/// web app stores the loaded model's recommendation there, which must not
/// be pinned over another model's.
struct AccountChatDefaults: Equatable {
    var systemPrompt: String?
    var systemVariables: String?
    var reasoningEnabled: Bool?
    var reasoningEffort: String?
    /// The web app's "Preserve thinking"; `nil` follows the loaded model.
    var preserveThinking: Bool?
    var sampling: [SamplingKey: Double] = [:]
    var maxTokens: Int?
    var seed: Int?
    /// The web app's "Auto-compact" switch; on unless turned off.
    var autoCompactEnabled = true
    /// Retrieval values (`ragSource`, `ragMode`, `ragTopK` and so on) a chat
    /// uses where it stores none.
    var retrieval: [String: JSONValue] = [:]
    /// The web app's "Search images" setting, kept for the whole install.
    var searchImages = false
    /// The web app's tool-loop settings, where the account has them.
    var maxToolCalls: Int?
    /// Minutes; 9999 is no limit.
    var toolCallTimeout: Int?
    var autoHealToolCalls: Bool?
    var nudgeToolCalls: Bool?
    var deduplicateToolCalls: Bool?
    /// Anthropic's fast mode, where the model has it.
    var fastMode = false
    private(set) var settings = JSONValue.null
    /// What the web app remembers per model ("Remember settings per model",
    /// on unless turned off), by model id.
    private var paramsByModel: [String: JSONValue] = [:]

    init() {}

    init(json settings: JSONValue) {
        autoCompactEnabled = settings["autoCompactEnabled"].bool ?? true
        retrieval = settings.object?.filter { $0.key.hasPrefix("rag") } ?? [:]
        searchImages = settings["searchImages"] == .bool(true)
        reasoningEnabled = settings["reasoningEnabled"].bool
        reasoningEffort = settings["reasoningEffort"].string
        preserveThinking = settings["preserveThinking"].bool
        maxToolCalls = settings["maxToolCallsPerMessage"].int.flatMap { $0 >= 0 ? $0 : nil }
        toolCallTimeout = settings["toolCallTimeout"].int.flatMap { $0 >= 1 ? $0 : nil }
        autoHealToolCalls = settings["autoHealToolCalls"].bool
        nudgeToolCalls = settings["nudgeToolCalls"].bool
        deduplicateToolCalls = settings["deduplicateToolCalls"].bool
        if settings["rememberParamsPerModel"].bool != false {
            paramsByModel = settings["inferenceParamsByModel"].object ?? [:]
        }
        self.settings = settings
        readParams(settings["inferenceParams"])
    }

    /// These defaults with what the web app remembers for a model over the
    /// account's own values, as it replays them when that model is loaded.
    func forModel(_ modelID: String, variant: String?) -> AccountChatDefaults {
        guard !paramsByModel.isEmpty else { return self }
        var ids = [modelID]
        // The web app files a model under its repo id, without the quantization.
        if let variant, modelID.lowercased().hasSuffix(":" + variant.lowercased()) {
            ids.append(String(modelID.dropLast(variant.count + 1)))
        }
        let entry = ids.lazy.compactMap { id in
            self.paramsByModel[id] ?? self.paramsByModel.first { ChatStore.sameModel($0.key, id) }?.value
        }.first
        guard let remembered = entry?.object, !remembered.isEmpty else { return self }
        var params = settings["inferenceParams"].object ?? [:]
        params.merge(remembered) { _, new in new }
        // A remembered min-p without a mode is one the user set.
        if remembered["minPMode"] == nil, remembered["minP"] != nil { params.removeValue(forKey: "minPMode") }
        var defaults = self
        defaults.readParams(.object(params))
        return defaults
    }

    private mutating func readParams(_ params: JSONValue) {
        systemPrompt = nil
        systemVariables = nil
        if let prompt = params["systemPrompt"].string,
           !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            systemPrompt = prompt
            systemVariables = params["systemVariables"].string
        }

        let source = settings["activePresetSource"].string
        let edited = settings["presetEditedKeys"]
        func userChose(_ key: String) -> Bool {
            if source == "custom" { return true }
            guard source == "modified" else { return false }
            return edited[key].bool == true || edited.stringArray.contains(key)
        }
        sampling = [:]
        for key in SamplingKey.allCases {
            guard let value = params[key.rawValue].double, key.bounds.contains(value) else { continue }
            switch key {
            case .repetitionPenalty:
                // Not a recommended value: any setting other than "off" is the user's.
                if value != 1 { sampling[key] = value }
            case .minP:
                if params["minPMode"].string != "server-default", userChose(key.rawValue) { sampling[key] = value }
            default:
                if userChose(key.rawValue) { sampling[key] = value }
            }
        }
        // A model's remembered "Max" is stored as 2^31 - 1: its whole window, not a cap.
        maxTokens = params["maxTokens"].int.flatMap { $0 > 0 && $0 < Int(Int32.max) && userChose("maxTokens") ? $0 : nil }
        seed = params["seed"].int.flatMap { SamplingKey.seedRange.contains($0) ? $0 : nil }
        fastMode = params["fastMode"] == .bool(true)
    }
}

// MARK: - Resolved values

/// What a reply is sent with, after the chat's own settings, this device's
/// choices and the account's defaults have been layered.
struct ResolvedChatSettings: Equatable {
    /// The prompt as written, before `{{variables}}` are filled in.
    var systemPrompt = ""
    var systemVariables = ""
    var sampling: [SamplingKey: Double] = [:]
    var seed: Int?
    var maxTokens: Int?
    var reasoningEnabled = true
    var reasoningEffort: String?
    var fastMode = false
}

// MARK: - System prompt variables

/// Fills `{{$date}}`, `{{$time}}`, `{{$now}}` and the chat's own variables
/// (a JSON object, dotted paths allowed) into a system prompt, as the web
/// app does. Unknown names are left as written.
enum SystemPromptTemplate {
    static func resolve(_ prompt: String, variables: String, at now: Date) -> String {
        guard prompt.contains("{{") else { return prompt }
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents(in: .current, from: now)
        let date = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let time = String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        let offset = TimeZone.current.secondsFromGMT(for: now) / 60
        let zone = String(format: "%@%02d:%02d", offset >= 0 ? "+" : "-", abs(offset) / 60, abs(offset) % 60)
        let builtIn = ["$date": date, "$time": time, "$now": "\(date)T\(time)\(zone)"]
        let custom = parseVariables(variables)

        guard let pattern = try? NSRegularExpression(pattern: #"\{\{\s*([a-zA-Z_$][a-zA-Z0-9_$.-]*)\s*\}\}"#) else {
            return prompt
        }
        let source = prompt as NSString
        var result = ""
        var cursor = 0
        for match in pattern.matches(in: prompt, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let whole = source.substring(with: match.range)
            let key = source.substring(with: match.range(at: 1))
            if let value = builtIn[key] {
                result += value
            } else if let value = lookup(key, in: custom) {
                result += value
            } else {
                result += whole
            }
            cursor = match.range.location + match.range.length
        }
        result += source.substring(from: cursor)
        return result
    }

    private static func parseVariables(_ raw: String) -> JSONValue {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = raw.data(using: .utf8),
              let json = try? JSONValue(data: data),
              json.object != nil else { return .null }
        return json
    }

    private static func lookup(_ path: String, in values: JSONValue) -> String? {
        let keys = path.split(separator: ".").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !keys.isEmpty else { return nil }
        var current = values
        for key in keys {
            guard let object = current.object, let next = object[key] else { return nil }
            current = next
        }
        switch current {
        case .null: return ""
        case .string(let text): return text
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let number):
            return number.rounded() == number && abs(number) < 1e15 ? String(Int64(number)) : String(number)
        case .array, .object:
            guard let data = try? JSONSerialization.data(withJSONObject: current.any, options: [.sortedKeys]) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
    }
}

// MARK: - Context usage and compaction

/// How full the model's context was after a reply (`metadata.contextUsage`).
struct ContextUsage: Equatable {
    var promptTokens: Int
    var completionTokens: Int
    var totalTokens: Int
    var contextTokens: Int?
    var cachedTokens: Int
    /// Prompt tokens a cloud provider wrote to its cache.
    var cacheWriteTokens = 0
    /// The model the figures belong to; another model counts differently.
    var modelID: String?

    var usedTokens: Int { contextTokens ?? totalTokens }

    init?(json: JSONValue) {
        guard let prompt = json["promptTokens"].int, let completion = json["completionTokens"].int else { return nil }
        promptTokens = prompt
        completionTokens = completion
        totalTokens = json["totalTokens"].int ?? prompt + completion
        contextTokens = json["contextTokens"].int
        cachedTokens = json["cachedTokens"].int ?? 0
        cacheWriteTokens = json["cacheWriteTokens"].int ?? 0
        modelID = json["modelId"].string
    }

    /// From a stream's trailing usage chunk and llama.cpp timings.
    init?(usage: JSONValue, timings: JSONValue, modelID: String?) {
        guard let prompt = usage["prompt_tokens"].int, let completion = usage["completion_tokens"].int else { return nil }
        promptTokens = prompt
        completionTokens = completion
        totalTokens = usage["total_tokens"].int ?? prompt + completion
        contextTokens = usage["context_tokens"].int
        cachedTokens = timings["cache_n"].int
            ?? usage["prompt_tokens_details"]["cached_tokens"].int
            ?? usage["cache_read_input_tokens"].int
            ?? 0
        cacheWriteTokens = usage["cache_creation_input_tokens"].int
            ?? usage["prompt_tokens_details"]["cache_write_tokens"].int
            ?? 0
        self.modelID = modelID
    }

    var storagePayload: [String: Any] {
        var payload: [String: Any] = [
            "promptTokens": promptTokens,
            "completionTokens": completionTokens,
            "totalTokens": totalTokens,
            "cachedTokens": cachedTokens,
        ]
        if let contextTokens { payload["contextTokens"] = contextTokens }
        if cacheWriteTokens > 0 { payload["cacheWriteTokens"] = cacheWriteTokens }
        if let modelID { payload["modelId"] = modelID }
        return payload
    }
}

/// The server's report that older turns were left out of the model's
/// context (`context_truncated`), read the way the web app reads it.
enum ContextTruncation {
    static func wasShortened(_ truncation: JSONValue) -> Bool {
        (truncation["dropped_messages"].int ?? 0) > 0
    }

    static func boundary(_ truncation: JSONValue) -> Int {
        guard wasShortened(truncation) else { return 0 }
        return truncation["boundary_messages"].int
            ?? (truncation["fits"].bool == true ? truncation["dropped_messages"].int ?? 0 : 0)
    }

    static func showsNotice(_ truncation: JSONValue, after previousBoundary: Int) -> Bool {
        wasShortened(truncation)
            && (truncation["checkpoint_started"].bool == true || boundary(truncation) > previousBoundary)
    }

    /// Short label for the divider.
    static func label(_ truncation: JSONValue) -> String {
        if truncation["summarized"].bool == true { return "Earlier messages summarized" }
        if truncation["summary_failed"].bool != nil { return "Older messages dropped" }
        return "Context compacted"
    }

    /// One sentence on what happened, for VoiceOver and the long press.
    static func explanation(_ truncation: JSONValue) -> String {
        if truncation["summarized"].bool == true {
            return "Older messages were summarized to make room. The chat continues from the summary and the most recent messages."
        }
        return "Older messages were left out of the model's context to make room. They are still here in the chat."
    }

    /// Folds a later report of the same reply into the earlier one.
    static func merge(_ current: JSONValue, _ incoming: JSONValue) -> JSONValue {
        guard var merged = current.object, let next = incoming.object else { return incoming }
        let previous = merged
        merged.merge(next) { _, new in new }
        merged["dropped_messages"] = .number(Double((current["dropped_messages"].int ?? 0) + (incoming["dropped_messages"].int ?? 0)))
        if previous["checkpoint_started"] != nil || next["checkpoint_started"] != nil {
            merged["checkpoint_started"] = .bool(
                current["checkpoint_started"].bool == true || incoming["checkpoint_started"].bool == true
            )
        }
        if let before = previous["prompt_tokens_before"] { merged["prompt_tokens_before"] = before }
        if next["prompt_tokens_after"] == nil, let after = previous["prompt_tokens_after"] {
            merged["prompt_tokens_after"] = after
        }
        for key in ["archived_messages", "recalled_chunks"] where previous[key] != nil || next[key] != nil {
            merged[key] = .number(Double((current[key].int ?? 0) + (incoming[key].int ?? 0)))
        }
        if incoming["fits"].bool == true {
            for key in ["irreducible_tokens", "latest_turn_tokens", "latest_turn_exact", "shared_prompt_tokens"] {
                merged.removeValue(forKey: key)
            }
        }
        return .object(merged)
    }
}
