// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Which thinking controls a cloud model takes, worked out on the phone the
/// way the web app does: per-provider tables first, then the server's model
/// catalog. A port of `getExternalReasoningCapabilities`, its tables and
/// `clampReasoningEffortToLevels` / `resolveExternalReasoningEffort` in
/// studio/frontend/src/features/chat/provider-capabilities.ts, and of the
/// catalog lookup in model-catalog.ts. Keep it in step with those files.
///
/// Not ported: vLLM's "reasoning model" switch and Ollama's per-model
/// thinking flag, which the web app keeps in the browser, and the catalog
/// bundled with the web app; the phone reads only the server's catalog.
enum CloudReasoningRules {
    /// Weakest first (`REASONING_EFFORT_SCALE`).
    static let effortScale = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// - Parameters:
    ///   - customStyle: a Custom connection's `reasoning_config` style, when it is on.
    ///   - live: the connection's `/api/providers/model-capabilities` entries.
    ///   - catalog: `/api/providers/model-catalog`.
    /// - Returns: nil when the model has no thinking control.
    static func reasoning(
        providerType: String, modelID: String, baseURL: String?, apiType: String?,
        customStyle: String?, live: [JSONValue], catalog: JSONValue
    ) -> CloudReasoning? {
        let type = providerType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if type == "github_copilot" { return nil }
        if type == "custom", apiType != "responses" {
            // The connection decides; a known model must not opt Custom in.
            guard let customStyle else { return nil }
            return customStyle == "reasoning_effort" || customStyle == "reasoning"
                ? CloudReasoning(levels: ["low", "medium", "high"], canTurnOff: true)
                : .onOff(canTurnOff: true)
        }
        let model = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let provider = effectiveProvider(type, apiType: apiType)
        guard !model.isEmpty else { return nil }
        let source = Source(live: live, catalog: catalog)

        if provider == "openrouter", !model.hasPrefix("openrouter/"),
           let listed = source.reasoning(provider, model) {
            return listed
        }
        if openRouterMandatory.contains(model.hasPrefix("~") ? String(model.dropFirst()) : model) {
            return .onOff(canTurnOff: false)
        }
        let matching = provider == "openrouter" && model.contains("/")
            ? model.components(separatedBy: "/").last ?? model
            : model

        switch provider {
        case "openrouter":
            // OpenRouter's reasoning parameter does nothing on other models.
            return .onOff(canTurnOff: true)
        case "kimi":
            return kimi(matching) ?? source.reasoning("kimi", model) ?? nil
        case "mistral":
            return mistral(matching) ?? source.reasoning("mistral", model) ?? nil
        case "minimax":
            return minimax(matching)
        case "gemini":
            // Compatible gateways drop Gemini's own thinking settings.
            if isGeminiCompatibleProxy(baseURL) { return nil }
            if let table = gemini(matching) { return table }
            if geminiImageHints.contains(where: model.contains) { return nil }
            return source.reasoning("gemini", model) ?? nil
        case "vertex":
            return gemini(matching) ?? source.reasoning("vertex", model) ?? nil
        case "ollama", "deepseek", "qwen", "qwencloud", "huggingface", "xai", "cohere", "vercel", "azure", "bedrock":
            return source.reasoning(provider, model) ?? nil
        case "vllm", "llama_cpp":
            return source.reasoning(provider, model, byName: true) ?? nil
        case "unsloth_studio":
            return source.reasoning("llama_cpp", model, byName: true) ?? nil
        case "openai", "openai_codex", "anthropic":
            let isOpenAI = provider != "anthropic"
            if let table = isOpenAI ? openAI(matching) : anthropic(matching) { return table }
            if isOpenAI, matches(matching, #"-chat(?:-latest)?$"#) { return nil }
            return source.reasoning(isOpenAI ? "openai" : "anthropic", matching) ?? nil
        default:
            return nil
        }
    }

    /// The level a model starts at when the chat has none saved
    /// (`resolveExternalReasoningEffort`): its own default, else Anthropic's
    /// highest, OpenAI's high, and medium elsewhere.
    static func startingEffort(_ reasoning: CloudReasoning, providerType: String, apiType: String?) -> String {
        let levels = reasoning.efforts
        if let preferred = reasoning.defaultEffort, levels.contains(preferred) { return preferred }
        let clamped = clamp("medium", to: levels)
        switch effectiveProvider(providerType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), apiType: apiType) {
        case "anthropic":
            return ["xhigh", "high"].first(where: levels.contains) ?? clamped
        case "openai":
            return ["high", "medium"].first(where: levels.contains) ?? clamped
        default:
            return levels.contains("medium") ? "medium" : clamped
        }
    }

    /// A saved level the model does not offer, moved down to the nearest one
    /// it does (or to the model's default, when it has one); only below every
    /// level does it move up. "none" is skipped unless asked for, and an old
    /// "xhigh" becomes "max" (`clampReasoningEffortToLevels`).
    static func clamp(_ preferred: String, to levels: [String], modelDefault: String? = nil) -> String {
        var candidate = preferred
        if candidate == "xhigh", !levels.contains("xhigh"), levels.contains("max") { candidate = "max" }
        if levels.contains(candidate) { return candidate }
        if let modelDefault, levels.contains(modelDefault) { return modelDefault }
        if let rank = effortScale.firstIndex(of: candidate) {
            let offered = effortScale.filter(levels.contains)
            let rungs = candidate == "none" ? offered : offered.filter { $0 != "none" }
            let searchable = rungs.isEmpty ? offered : rungs
            let below = searchable.filter { (effortScale.firstIndex(of: $0) ?? 0) < rank }
            if let nearest = below.last ?? searchable.first { return nearest }
        }
        return levels.first ?? "low"
    }

    /// A Custom connection on the Responses API is OpenAI's.
    private static func effectiveProvider(_ type: String, apiType: String?) -> String {
        type == "custom" && apiType == "responses" ? "openai" : type
    }

    // MARK: Provider tables

    private static let openRouterMandatory: Set<String> = [
        "google/gemini-pro-latest", "baidu/cobuddy:free", "inclusionai/ring-2.6-1t:free", "deepseek/deepseek-r1",
    ]

    private struct TableEntry {
        var prefixes: [String]
        var canTurnOff: Bool
        var levels: [String]
    }

    /// First match wins.
    private static let anthropicTable = [
        // Return 400 for disabled thinking.
        TableEntry(prefixes: ["claude-fable-5", "claude-mythos-5", "claude-opus-5-5"], canTurnOff: false,
                   levels: ["low", "medium", "high", "xhigh", "max"]),
        TableEntry(prefixes: ["claude-opus-5", "claude-sonnet-5", "claude-opus-4-8", "claude-opus-4-7"], canTurnOff: true,
                   levels: ["low", "medium", "high", "xhigh", "max"]),
        TableEntry(prefixes: ["claude-opus-4-6", "claude-sonnet-4-6"], canTurnOff: true,
                   levels: ["low", "medium", "high", "max"]),
        TableEntry(prefixes: ["claude-opus-4-5", "claude-sonnet-4-5", "claude-haiku-4-5"], canTurnOff: true,
                   levels: ["low", "medium", "high"]),
        TableEntry(prefixes: [
            "claude-opus-4-1", "claude-opus-4-0", "claude-opus-4-2025",
            "claude-sonnet-4-0", "claude-sonnet-4-2025", "claude-3-7-sonnet",
        ], canTurnOff: true, levels: ["low", "medium", "high"]),
    ]

    private static let openAITable = [
        TableEntry(prefixes: ["gpt-6-astra"], canTurnOff: false, levels: ["low", "medium", "high", "xhigh", "max"]),
        TableEntry(prefixes: ["gpt-5.5-pro", "gpt-5.4-pro"], canTurnOff: false, levels: ["medium", "high", "xhigh"]),
        TableEntry(prefixes: ["gpt-5.6", "gpt-5.5", "gpt-5.4"], canTurnOff: true, levels: ["low", "medium", "high", "xhigh"]),
        TableEntry(prefixes: ["gpt-5.3-codex"], canTurnOff: true, levels: ["low", "medium", "high", "xhigh"]),
        TableEntry(prefixes: ["gpt-5.2"], canTurnOff: true, levels: ["low", "medium", "high", "xhigh"]),
        TableEntry(prefixes: ["gpt-5.1-codex-max"], canTurnOff: false, levels: ["low", "medium", "high", "xhigh"]),
        TableEntry(prefixes: ["gpt-5.1-codex"], canTurnOff: false, levels: ["low", "medium", "high"]),
        TableEntry(prefixes: ["gpt-5.1"], canTurnOff: true, levels: ["low", "medium", "high"]),
        TableEntry(prefixes: ["gpt-5-codex"], canTurnOff: false, levels: ["low", "medium", "high"]),
        TableEntry(prefixes: ["gpt-5"], canTurnOff: false, levels: ["minimal", "low", "medium", "high"]),
        TableEntry(prefixes: ["o3"], canTurnOff: false, levels: ["low", "medium", "high"]),
    ]

    private static func anthropic(_ model: String) -> CloudReasoning? {
        lookUp(model, in: anthropicTable)
    }

    private static func openAI(_ model: String) -> CloudReasoning? {
        // Chat aliases reject reasoning, and the prefixes would match them.
        if matches(model, #"-chat(?:-latest)?$"#) { return nil }
        return lookUp(model, in: openAITable)
    }

    private static func lookUp(_ model: String, in table: [TableEntry]) -> CloudReasoning? {
        guard let entry = table.first(where: { matchesPrefix(model, $0.prefixes) }) else { return nil }
        return CloudReasoning(levels: entry.levels, canTurnOff: entry.canTurnOff)
    }

    /// `matchesModelPrefix`: the prefix itself, then a dash, or a dated
    /// suffix after a prefix ending in four or more digits.
    private static func matchesPrefix(_ model: String, _ prefixes: [String]) -> Bool {
        prefixes.contains { prefix in
            if model == prefix { return true }
            guard model.hasPrefix(prefix) else { return false }
            let rest = model.dropFirst(prefix.count)
            if rest.hasPrefix("-") { return true }
            let trailingDigits = prefix.reversed().prefix { $0.isASCII && $0.isNumber }.count
            return trailingDigits >= 4 && (rest.first.map { $0.isASCII && $0.isNumber } ?? false)
        }
    }

    private static func minimax(_ model: String) -> CloudReasoning? {
        if model == "minimax-m4" || model.hasPrefix("minimax-m3.1") {
            return CloudReasoning(
                levels: ["low", "medium", "high", "xhigh", "max"], canTurnOff: false,
                defaultEffort: model == "minimax-m4" ? "max" : nil
            )
        }
        return model == "minimax-m3" ? .onOff(canTurnOff: true) : nil
    }

    /// Kimi's web search needs thinking off, except on kimi-k3, which
    /// cannot stop thinking (`kimiSearchExcludesThinking`).
    static func kimiSearchExcludesThinking(providerType: String, modelID: String) -> Bool {
        providerType == "kimi"
            && !matches(modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), #"^kimi-k3(?:$|[.-])"#)
    }

    private static func kimi(_ model: String) -> CloudReasoning? {
        if matches(model, #"^kimi-k3(?:$|[.-])"#) {
            // The API's own default; a chat's medium would clamp down to low.
            return CloudReasoning(levels: ["low", "high", "max"], canTurnOff: false, defaultEffort: "max")
        }
        if model == "kimi-k2-thinking" { return .onOff(canTurnOff: false) }
        if model == "kimi-k2.6" { return .onOff(canTurnOff: true) }
        return nil
    }

    private static func mistral(_ model: String) -> CloudReasoning? {
        if model == "magistral-medium-latest" {
            return CloudReasoning(levels: ["medium", "high"], canTurnOff: false)
        }
        if model == "mistral-small-latest" || model == "mistral-vibe-cli-latest" {
            return CloudReasoning(levels: ["high"], canTurnOff: true)
        }
        return nil
    }

    private static let geminiImageHints = ["-image", "nano-banana"]

    private static func gemini(_ model: String) -> CloudReasoning? {
        let m = model.lowercased()
        if geminiImageHints.contains(where: m.contains) { return nil }
        if m.hasPrefix("gemini-2.5-flash-lite") {
            return CloudReasoning(levels: ["minimal", "low", "medium", "high", "max"], canTurnOff: true)
        }
        // Gemini 3.x Pro, 3.7/3.8 Flash and Gemini 4+ cannot turn thinking off.
        if matches(m, #"^gemini-(?:3\.[78]-flash|(?:[4-9]|\d{2,})(?:\.\d+)?)(?:-|$)"#)
            || matches(m, #"^gemini-3(\.\d+)?-pro"#) || m.hasPrefix("gemini-pro-latest") {
            return CloudReasoning(levels: ["low", "medium", "high"], canTurnOff: false)
        }
        if matches(m, #"^gemini-3(\.\d+)?-flash"#) || m.hasPrefix("gemini-flash-latest") || m.hasPrefix("gemini-flash-lite-latest") {
            return CloudReasoning(levels: ["minimal", "low", "medium", "high"], canTurnOff: false)
        }
        if m.hasPrefix("gemini-2.5-pro") {
            return CloudReasoning(levels: ["low", "medium", "high", "max"], canTurnOff: false)
        }
        if m.hasPrefix("gemini-2.5-flash") {
            return CloudReasoning(levels: ["low", "medium", "high", "max"], canTurnOff: true)
        }
        return nil
    }

    private static func isGeminiCompatibleProxy(_ baseURL: String?) -> Bool {
        guard let baseURL, let host = URLComponents(string: baseURL)?.host?.lowercased(), !host.isEmpty else { return false }
        return host != "generativelanguage.googleapis.com"
    }

    // MARK: The model catalog

    /// How a provider takes the catalog's levels (`CATALOG_REASONING_WIRE`):
    /// `levels` nil passes every level, empty means on or off only.
    private struct Wire {
        var levels: [String]?
        var aliases: [String: String] = [:]
        /// Off is the provider's own switch; otherwise only a "none" level turns it off.
        var unifiedOff = true
    }

    private static let wires: [String: Wire] = [
        "openrouter": Wire(levels: nil),
        "openai": Wire(levels: nil, unifiedOff: false),
        "openai_codex": Wire(levels: nil, unifiedOff: false),
        "anthropic": Wire(levels: nil),
        "gemini": Wire(levels: ["minimal", "low", "medium", "high", "xhigh", "max"]),
        "mistral": Wire(levels: ["high"]),
        "kimi": Wire(levels: []),
        "deepseek": Wire(levels: ["low", "high", "max"], aliases: ["minimal": "low", "medium": "high", "xhigh": "high"]),
        "qwen": Wire(levels: []),
        "qwencloud": Wire(levels: []),
        "huggingface": Wire(levels: nil),
        "xai": Wire(levels: ["low", "medium", "high", "xhigh"]),
        "cohere": Wire(levels: []),
        "vercel": Wire(levels: nil),
        "azure": Wire(levels: ["minimal", "low", "medium", "high", "xhigh"], unifiedOff: false),
        "bedrock": Wire(levels: nil),
        "vertex": Wire(levels: ["minimal", "low", "medium", "high", "xhigh", "max"]),
        "ollama": Wire(levels: nil),
        "vllm": Wire(levels: nil),
        "llama_cpp": Wire(levels: ["low", "medium", "high"], aliases: ["minimal": "low", "xhigh": "high", "max": "high"]),
    ]

    /// What a catalog says about one model (`ModelCatalogEntry`).
    private struct Entry {
        var reasoning: Bool
        var efforts: [String]
        var mandatory: Bool
        var defaultEffort: String?

        /// A model-capabilities entry (`fromLiveModel`).
        init(live: JSONValue) {
            let reasoning = live["reasoning"]
            self.reasoning = reasoning.object != nil
            efforts = CloudReasoningRules.sorted(reasoning["supported_efforts"].stringArray)
            mandatory = reasoning["mandatory"].bool == true
            defaultEffort = reasoning["default_effort"].string.flatMap { CloudReasoningRules.effortScale.contains($0) ? $0 : nil }
        }

        /// A model-catalog entry (`fromSnapshotEntry`).
        init(catalog: JSONValue) {
            reasoning = catalog["reasoning"].bool == true
            efforts = CloudReasoningRules.sorted(catalog["efforts"].stringArray)
            mandatory = reasoning && catalog["toggle"].bool != true && !efforts.contains("none")
        }

        /// `projectCatalogEntry`; nil when the model does not think.
        func reasoning(through wire: Wire) -> CloudReasoning? {
            guard reasoning else { return nil }
            let canTurnOff = wire.unifiedOff ? !mandatory : efforts.contains("none")
            var levels: [String] = []
            if wire.levels?.isEmpty != true {
                let mapped = efforts.filter { $0 != "none" }
                    .map { wire.aliases[$0] ?? $0 }
                    .filter { wire.levels?.contains($0) ?? true }
                levels = CloudReasoningRules.sorted(mapped)
            }
            if levels.isEmpty { return .onOff(canTurnOff: canTurnOff) }
            return CloudReasoning(
                levels: levels, canTurnOff: canTurnOff,
                defaultEffort: defaultEffort.map { wire.aliases[$0] ?? $0 }
            )
        }
    }

    private struct Source {
        var live: [JSONValue]
        var catalog: JSONValue

        /// `catalogCapabilities`: nil when the catalog does not know the
        /// model, `.some(nil)` when it knows it does not think.
        func reasoning(_ provider: String, _ model: String, byName: Bool = false) -> CloudReasoning?? {
            guard let wire = CloudReasoningRules.wires[provider] else { return nil }
            let entry = byName ? localServerEntry(model) : entry(provider, model)
            return entry.map { $0.reasoning(through: wire) }
        }

        /// `resolveModelCatalogEntry`: the provider's own list first.
        private func entry(_ provider: String, _ model: String) -> Entry? {
            let candidates = CloudModel(providerID: "", providerType: provider, providerName: "", modelID: model).catalogIDs
            for candidate in candidates {
                if let listed = live.first(where: {
                    $0["id"].string?.trimmingCharacters(in: .whitespaces).lowercased() == candidate
                }) {
                    return Entry(live: listed)
                }
            }
            let namespace = ["openai_codex": "openai", "qwencloud": "qwen"][provider] ?? provider
            let models = catalog["providers"][namespace]
            if let known = candidates.lazy.map({ models[$0] }).first(where: { $0.object != nil }) {
                return Entry(catalog: known)
            }
            guard provider == "ollama", let base = candidates.last else { return nil }
            // Ollama refuses a thinking request on an instruct-only tag.
            if model.contains("instruct") { return nil }
            let ids = (models.object ?? [:]).keys.sorted()
            if let id = ids.first(where: { Self.baseName($0) == base }) {
                return Entry(catalog: models[id])
            }
            return entryByName(model)
        }

        private static func baseName(_ id: String) -> String {
            guard let tag = id.firstIndex(of: ":"), tag > id.startIndex else { return id }
            return String(id[..<tag])
        }

        /// `resolveLocalServerCatalogEntry`: a local server names a model
        /// after its repo or file, maybe a shard; a dated one falls back to
        /// its family.
        private func localServerEntry(_ model: String) -> Entry? {
            var repo = model.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
            repo = replacingFirst(#"-gguf(?=$|:)"#, in: repo)
            repo = replacingFirst(#"-\d{5}-of-\d{5}(?=\.gguf$)"#, in: repo)
            if let entry = entryByName(repo) { return entry }
            let bare = CloudReasoningRules.bareName(repo)
            let undated = replacingFirst(#"-\d{4}$"#, in: bare)
            return undated != bare ? entryByName(undated) : nil
        }

        private func replacingFirst(_ pattern: String, in text: String) -> String {
            guard let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return text }
            return text.replacingCharacters(in: range, with: "")
        }

        /// `resolveModelCatalogEntryByName`: the first catalog model with the
        /// same bare name, else the same family (sizes dropped). The server's
        /// JSON order is not kept, so ids are taken in sorted order.
        private func entryByName(_ model: String) -> Entry? {
            let name = CloudReasoningRules.bareName(model)
            let family = CloudReasoningRules.family(name)
            var familyMatch: JSONValue?
            for namespace in CloudReasoningRules.nameIndexNamespaces {
                let models = catalog["providers"][namespace]
                for id in (models.object ?? [:]).keys.sorted() {
                    let bare = CloudReasoningRules.bareName(id)
                    if bare == name { return Entry(catalog: models[id]) }
                    if familyMatch == nil, CloudReasoningRules.family(bare) != bare, CloudReasoningRules.family(bare) == family {
                        familyMatch = models[id]
                    }
                }
            }
            return familyMatch.map(Entry.init(catalog:))
        }
    }

    private static let nameIndexNamespaces = [
        "openrouter", "huggingface", "lmstudio", "ollama", "openai", "deepseek",
        "qwen", "kimi", "mistral", "gemini", "anthropic",
    ]

    /// `bareModelName`: no owner, file extension, tag or quantization.
    private static func bareName(_ id: String) -> String {
        var name = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        name = name.components(separatedBy: "/").last ?? name
        if name.hasSuffix(".gguf") { name.removeLast(5) }
        if let tag = name.firstIndex(of: ":"), tag > name.startIndex { name = String(name[..<tag]) }
        return name.replacingOccurrences(
            of: #"-(?:ud-)?(?:i?q\d[a-z0-9_]*|f16|bf16|fp16|fp8)$"#, with: "", options: .regularExpression
        )
    }

    /// `modelFamily`: the bare name without its sizes.
    private static func family(_ bare: String) -> String {
        bare.components(separatedBy: "-")
            .filter { !matches($0, #"^(?:\d+(?:\.\d+)?[bm]|a\d+b)$"#) }
            .joined(separator: "-")
    }

    private static func sorted(_ levels: [String]) -> [String] {
        effortScale.filter(levels.contains)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
