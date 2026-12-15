// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A connection saved on the Studio server (Settings › Connections in the web
/// app): a cloud provider such as OpenAI or Anthropic, or another
/// OpenAI-compatible server. The server holds the credential; the phone only
/// names the connection by ID.
struct ProviderConnection: Identifiable, Equatable {
    var id: String
    var providerType: String
    var name: String
    var isEnabled: Bool
    var hasAPIKey: Bool
    var authKind: String
    var authStatus: String
    /// Model IDs switched on for this connection.
    var models: [String]
    /// The provider's whole catalog as last fetched, switched on or not.
    var availableModels: [String]
    /// The connection's saved output cap ("Max output tokens"), if set.
    var maxOutputTokens: Int?
    /// The connection's "Auto-compact" settings: a token count, a percent
    /// of the window (overall or per model), and how older turns go.
    var autoCompactTokens: Int?
    var autoCompactPercent: Int?
    var autoCompactPercentByModel: [String: Int] = [:]
    var compactionMode: String?
    /// Where the connection sends requests and which OpenAI API it speaks,
    /// which decide whether the provider's own code sandbox is reachable.
    var baseURL: String?
    var apiType: String?
    /// A Custom connection's reasoning contract (`reasoning_config`), when it
    /// is switched on: how the server sends thinking to it.
    var reasoningStyle: String?

    init?(json: JSONValue) {
        guard let id = json["id"].string, let type = json["provider_type"].string else { return nil }
        self.id = id
        providerType = type
        let label = json["display_name"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        name = label.isEmpty ? type : label
        isEnabled = json["is_enabled"].bool ?? true
        hasAPIKey = json["has_api_key"].bool ?? false
        authKind = json["auth_kind"].string ?? "api_key"
        authStatus = json["auth_status"].string ?? "disconnected"
        models = json["models"].stringArray
        availableModels = json["available_models"].stringArray
        // Below 64 the web app treats a cap as unset.
        maxOutputTokens = json["max_output_tokens"].int.flatMap { $0 >= 64 ? $0 : nil }
        autoCompactTokens = json["auto_compact_tokens"].int
        autoCompactPercent = json["auto_compact_percent"].int
        for (model, percent) in json["auto_compact_percent_by_model"].object ?? [:] {
            if let percent = percent.int { autoCompactPercentByModel[model] = percent }
        }
        compactionMode = json["compaction_mode"].string
        baseURL = json["base_url"].string
        apiType = json["api_type"].string
        let reasoning = json["reasoning_config"]
        let styles: Set<String> = ["reasoning_effort", "reasoning", "thinking", "chat_template_kwargs.enable_thinking"]
        if type == "custom", apiType != "responses", reasoning["enabled"].bool == true,
           let style = reasoning["style"].string, styles.contains(style) {
            reasoningStyle = style
        }
    }

    /// What a request through this connection sends so a long chat is
    /// shortened instead of failing, matching the web app. Without a known
    /// window the server applies the percent to the window it reports. With
    /// the account's Auto-compact off only the connection's mode is sent.
    func compactionFields(for model: String, autoCompact: Bool) -> [String: Any] {
        var fields: [String: Any] = [:]
        if compactionMode == "rolling" || compactionMode == "checkpoint" {
            fields["compaction_mode"] = compactionMode
        }
        guard autoCompact else { return fields }
        fields["context_overflow"] = "truncate_oldest"
        let percent = (autoCompactPercentByModel[model] ?? autoCompactPercent).flatMap { (10...100).contains($0) ? $0 : nil }
        if let percent {
            fields["compaction_percent"] = percent
        } else if let tokens = autoCompactTokens, tokens >= 1_000 {
            fields["compaction_threshold"] = min(tokens, 1_200_000)
            fields["compaction_uncapped"] = true
        }
        return fields
    }

    /// Self-hosted presets usually run without a key.
    private static let keylessTypes: Set<String> = [
        "custom", "ollama", "llama_cpp", "vllm", "unsloth_studio", "lemonade",
    ]

    /// Why a chat through this connection is likely to fail, if it is.
    var problem: String? {
        if authKind == "api_key" {
            if hasAPIKey || Self.keylessTypes.contains(providerType) { return nil }
            return "No API key saved on the server"
        }
        return authStatus == "connected" ? nil : "Sign in again in Full Studio"
    }
}

/// What a provider type can do, from the server's provider registry.
struct ProviderTraits: Equatable {
    var supportsVision = true
    var supportsStudioTools = false

    init() {}

    init(json: JSONValue) {
        supportsVision = json["supports_vision"].bool ?? true
        supportsStudioTools = json["supports_studio_tools"].bool ?? false
    }
}

/// Reasoning controls a cloud model accepts (`CloudReasoningRules`).
struct CloudReasoning: Equatable, Codable {
    /// "none" first when thinking can be turned off, then the levels, weakest first.
    var efforts: [String]
    var mandatory: Bool
    var defaultEffort: String?
    /// Thinking is only switched on or off (`thinking.type`), with no level.
    /// Nil in a model saved by an older build, whose reasoning always had levels.
    var onOffOnly: Bool?

    /// A model that takes a level, `levels` weakest first.
    init(levels: [String], canTurnOff: Bool, defaultEffort: String? = nil) {
        let levels = levels.filter { $0 != "none" }
        efforts = canTurnOff ? ["none"] + levels : levels
        mandatory = !canTurnOff
        self.defaultEffort = defaultEffort.flatMap { levels.contains($0) ? $0 : nil }
    }

    static func onOff(canTurnOff: Bool) -> CloudReasoning {
        var reasoning = CloudReasoning(levels: [], canTurnOff: canTurnOff)
        reasoning.onOffOnly = true
        return reasoning
    }

    /// Levels the user can pick; "none" is the off switch, not a level.
    var levels: [String] { efforts.filter { $0 != "none" } }
    var canTurnOff: Bool { !mandatory && efforts.contains("none") }
    var takesEffort: Bool { onOffOnly != true }
}

/// The cloud model the phone chats with, in place of the model loaded on the
/// server, or the model on this device (`OnDeviceModels`). Kept across launches.
struct CloudModel: Identifiable, Equatable, Codable {
    var providerID: String
    var providerType: String
    var providerName: String
    var modelID: String
    var supportsVision = true
    var supportsStudioTools = false
    var reasoning: CloudReasoning?
    /// The most the model writes in one answer, as the provider's catalog
    /// lists it. Only OpenRouter's catalog says.
    var maxOutputTokens: Int?
    /// The model's context window, from the server's model catalog.
    var contextWindow: Int?
    /// The connection's base URL and API type, as `ProviderConnection` has them.
    var baseURL: String?
    var apiType: String?

    /// The identifier the web app stores on a thread for this model, so a chat
    /// started on the phone reopens there with the same model selected.
    var id: String {
        isOnDevice
            ? OnDeviceModels.id(engine: providerID, model: modelID)
            : Self.threadModelID(providerID: providerID, modelID: modelID)
    }

    /// Answers on this device: `providerID` names the engine.
    var isOnDevice: Bool { providerType == OnDeviceModels.providerType }

    /// A downloaded GGUF model, run on this device with llama.cpp.
    var runsLlama: Bool { isOnDevice && providerID == OnDeviceModels.llamaEngine }

    var title: String {
        if runsLlama, let model = LlamaCatalog.model(id: id) {
            return model.name
        }
        return LocalModel.shortName(modelID)
    }

    /// The highest temperature the settings offer: Apple's model takes up to 1.
    var maxTemperature: Double {
        isOnDevice && !runsLlama ? 1 : 2
    }

    static func threadModelID(providerID: String, modelID: String) -> String {
        "external::\(providerID)::\(encodeURIComponent(modelID))"
    }

    /// The connection and model named by a thread's model id, if it names one.
    static func parseThreadModelID(_ id: String) -> (providerID: String, modelID: String)? {
        let prefix = "external::"
        guard id.hasPrefix(prefix) else { return nil }
        let rest = id.dropFirst(prefix.count)
        guard let separator = rest.range(of: "::") else { return nil }
        let provider = String(rest[..<separator.lowerBound])
        let encoded = String(rest[separator.upperBound...])
        guard !provider.isEmpty, !encoded.isEmpty else { return nil }
        return (provider, encoded.removingPercentEncoding ?? encoded)
    }

    /// Matches JavaScript's `encodeURIComponent`, which the web app uses here.
    static func encodeURIComponent(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.!~*'()")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Fields that route a `/v1/chat/completions` request through the saved
    /// connection. With no key in the request the server uses its stored one
    /// and its own saved base URL and API type.
    var routingFields: [String: Any] {
        [
            "provider_id": providerID,
            "provider_type": providerType,
            "external_model": modelID,
        ]
    }

    // MARK: Persistence

    private static let defaultsKey = "chat.cloudModel"

    static func restore() -> CloudModel? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(CloudModel.self, from: data)
    }

    static func persist(_ model: CloudModel?) {
        guard let model, let data = try? JSONEncoder().encode(model) else {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
            return
        }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}

// MARK: Provider-hosted tools

/// Tools some providers run themselves, as the web app decides
/// (`provider-capabilities.ts`). Their code sandbox runs on the provider's
/// machines and is billed by them; Studio's own code tools run on the
/// computer Studio is installed on.
extension CloudModel {
    /// This provider and model run code in the provider's own sandbox
    /// (`providerSupportsBuiltinCodeExecution`).
    var runsHostedCode: Bool {
        let model = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !model.isEmpty else { return false }
        if providerType == "anthropic" {
            return Self.anthropicCodeExecutionPrefixes.contains { model.hasPrefix($0) }
        }
        if usesOpenAIHostedResponses {
            return Self.openAICodeExecutionPrefixes.contains { model.hasPrefix($0) }
        }
        if providerType == "gemini" {
            // Image models reject text tools, and compatible proxies skip the native translator.
            if Self.isGeminiCompatibleProxy(baseURL) || model.contains("-image") || model.contains("nano-banana") {
                return false
            }
            return model.hasPrefix("gemini-")
        }
        return false
    }

    /// The provider ships a code sandbox at all, whatever the model
    /// (`providerHostsCodeExecution`). Code there never falls back to
    /// Studio's own tools.
    var providerHostsCode: Bool {
        ["openai", "anthropic", "gemini"].contains(providerType)
            || (providerType == "custom" && usesOpenAIHostedResponses)
    }

    /// Anthropic reads web pages itself (`providerSupportsBuiltinWebFetch`).
    var fetchesPages: Bool { providerType == "anthropic" }

    /// This provider and model make pictures themselves
    /// (`providerSupportsBuiltinImageGeneration`).
    var makesImages: Bool {
        let model = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !model.isEmpty else { return false }
        if usesOpenAIHostedResponses {
            return Self.openAIImageGenerationPrefixes.contains { model.hasPrefix($0) }
        }
        if providerType == "gemini" || providerType == "vertex" {
            let native = Self.isNativeVertex(baseURL) || (providerType == "gemini" && !Self.isGeminiCompatibleProxy(baseURL))
            return native && (model.contains("-image") || model.contains("nano-banana"))
        }
        return false
    }

    private static let anthropicCodeExecutionPrefixes = [
        "claude-opus-5", "claude-sonnet-5", "claude-fable-5", "claude-mythos-5",
        "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-sonnet-4-6",
        "claude-opus-4-5", "claude-sonnet-4-5", "claude-haiku-4-5",
        "claude-opus-4-1", "claude-opus-4", "claude-sonnet-4",
    ]

    private static let openAICodeExecutionPrefixes = ["gpt-5.6", "gpt-5.5-pro", "gpt-5.5"]

    private static let openAIImageGenerationPrefixes = [
        "gpt-5.5-pro", "gpt-5.5", "gpt-5.4-pro", "gpt-5.4", "gpt-5.3", "gpt-5.2", "gpt-5.1", "gpt-5", "o3",
    ]

    /// OpenAI's own cloud (or Azure's) through the Responses API.
    var usesOpenAIHostedResponses: Bool {
        if providerType == "openai" { return Self.isOpenAICloud(baseURL) }
        let base = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return providerType == "custom" && apiType == "responses" && !base.isEmpty && Self.isOpenAICloud(baseURL)
    }

    private static func host(_ url: String) -> String? {
        guard let components = URLComponents(string: url), components.scheme != nil,
              let host = components.host, !host.isEmpty else { return nil }
        return host.lowercased()
    }

    /// No base URL means the provider's default, OpenAI itself.
    private static func isOpenAICloud(_ baseURL: String?) -> Bool {
        guard let baseURL, !baseURL.isEmpty else { return true }
        guard let host = host(baseURL) else { return false }
        return host == "api.openai.com" || host.hasSuffix(".openai.azure.com") || host.hasSuffix(".services.ai.azure.com")
    }

    private static func isGeminiCompatibleProxy(_ baseURL: String?) -> Bool {
        guard let baseURL, !baseURL.isEmpty, let host = host(baseURL) else { return false }
        return host != "generativelanguage.googleapis.com"
    }

    /// Vertex AI's own API; its /endpoints/openapi path is OpenAI-compatible.
    private static func isNativeVertex(_ baseURL: String?) -> Bool {
        guard let baseURL, let host = host(baseURL),
              host == "aiplatform.googleapis.com" || host.hasSuffix("-aiplatform.googleapis.com") else { return false }
        return !(URLComponents(string: baseURL)?.path.lowercased().contains("/endpoints/openapi") ?? false)
    }
}

/// Which code tools the Code toggle sends (`selectCodeToolNames` in the web
/// app). A provider with its own sandbox keeps it: a model there that cannot
/// use it runs no code rather than falling back to the user's computer.
struct CodeToolNames: Equatable {
    /// Studio's tools, run on the computer Studio is installed on.
    var local: [String] = []
    /// The provider's own, run and billed by the provider.
    var hosted: [String] = []

    static func select(codeOn: Bool, runsHostedCode: Bool, providerHostsCode: Bool) -> CodeToolNames {
        guard codeOn else { return CodeToolNames() }
        if runsHostedCode { return CodeToolNames(hosted: ["code_execution"]) }
        if providerHostsCode { return CodeToolNames() }
        // edit_file is local only: hosted code keeps its files in the provider's sandbox.
        return CodeToolNames(local: ["python", "terminal", "edit_file", "view_image"])
    }
}
