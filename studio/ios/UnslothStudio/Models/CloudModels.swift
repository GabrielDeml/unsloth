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
    /// The connection's saved output cap ("Max output tokens"), if set.
    var maxOutputTokens: Int?
    /// The connection's "Auto-compact" settings: a token count, a percent
    /// of the window (overall or per model), and how older turns go.
    var autoCompactTokens: Int?
    var autoCompactPercent: Int?
    var autoCompactPercentByModel: [String: Int] = [:]
    var compactionMode: String?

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
        // Below 64 the web app treats a cap as unset.
        maxOutputTokens = json["max_output_tokens"].int.flatMap { $0 >= 64 ? $0 : nil }
        autoCompactTokens = json["auto_compact_tokens"].int
        autoCompactPercent = json["auto_compact_percent"].int
        for (model, percent) in json["auto_compact_percent_by_model"].object ?? [:] {
            if let percent = percent.int { autoCompactPercentByModel[model] = percent }
        }
        compactionMode = json["compaction_mode"].string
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

/// Reasoning controls a cloud model accepts, from the provider's own catalog.
struct CloudReasoning: Equatable, Codable {
    var efforts: [String]
    var mandatory: Bool
    var defaultEffort: String?

    init?(json: JSONValue) {
        let efforts = json["supported_efforts"].stringArray
        guard !efforts.isEmpty else { return nil }
        self.efforts = efforts
        mandatory = json["mandatory"].bool ?? false
        defaultEffort = json["default_effort"].string
    }

    /// Levels the user can pick; "none" is the off switch, not a level.
    var levels: [String] { efforts.filter { $0 != "none" } }
    var canTurnOff: Bool { !mandatory && efforts.contains("none") }
}

/// The cloud model the phone chats with, in place of the model loaded on the
/// server. Kept across launches.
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

    /// The identifier the web app stores on a thread for this model, so a chat
    /// started on the phone reopens there with the same model selected.
    var id: String { Self.threadModelID(providerID: providerID, modelID: modelID) }

    var title: String { LocalModel.shortName(modelID) }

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
    private static func encodeURIComponent(_ value: String) -> String {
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
