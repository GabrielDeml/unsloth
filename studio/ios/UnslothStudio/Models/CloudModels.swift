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

    /// The identifier the web app stores on a thread for this model, so a chat
    /// started on the phone reopens there with the same model selected.
    var id: String { Self.threadModelID(providerID: providerID, modelID: modelID) }

    var title: String { LocalModel.shortName(modelID) }

    static func threadModelID(providerID: String, modelID: String) -> String {
        "external::\(providerID)::\(encodeURIComponent(modelID))"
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
