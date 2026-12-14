// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// What the server's catalogs say about one cloud model, for its Info
/// view: the provider's own list first, the server's model catalog filling
/// what it leaves out, as the web app resolves it (`resolveModelCatalogEntry`).
struct CloudModelInfo: Equatable {
    /// "text", "image" and so on; nil when no catalog says.
    var inputs: [String]?
    var contextWindow: Int?
    var maxOutputTokens: Int?
    var reasoning = false
    /// Weakest first, "none" included when it can be turned off.
    var efforts: [String] = []
    var reasoningMandatory = false

    private static let effortScale = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// An entry of `/api/providers/model-capabilities`.
    init(live entry: JSONValue) {
        inputs = Self.list(entry["input_modalities"])
        maxOutputTokens = entry["max_output_tokens"].int.flatMap { $0 > 0 ? $0 : nil }
        let reasoning = entry["reasoning"]
        self.reasoning = reasoning.object != nil
        efforts = Self.sorted(reasoning["supported_efforts"].stringArray)
        reasoningMandatory = reasoning["mandatory"].bool == true
    }

    /// An entry of `/api/providers/model-catalog`.
    init(catalog entry: JSONValue) {
        inputs = Self.list(entry["input"])
        contextWindow = entry["context"].int.flatMap { $0 > 0 ? $0 : nil }
        reasoning = entry["reasoning"].bool == true
        efforts = Self.sorted(entry["efforts"].stringArray)
        reasoningMandatory = reasoning && entry["toggle"].bool != true && !efforts.contains("none")
    }

    static func list(_ value: JSONValue) -> [String]? {
        if case .array = value { return value.stringArray }
        return nil
    }

    private static func sorted(_ levels: [String]) -> [String] {
        effortScale.filter(levels.contains)
    }
}

extension ChatStore {
    /// Reads both catalogs for one model of a connection. Nil when neither
    /// knows it or neither could be read.
    func cloudModelInfo(_ modelID: String, in connection: ProviderConnection) async -> CloudModelInfo? {
        let model = CloudModel(
            providerID: connection.id, providerType: connection.providerType,
            providerName: connection.name, modelID: modelID
        )
        let candidates = model.catalogIDs
        async let listed = try? api.send(
            "POST", "/api/providers/model-capabilities",
            body: ["provider_id": connection.id, "provider_type": connection.providerType],
            timeout: 30
        )
        async let catalog = try? api.send("GET", "/api/providers/model-catalog", timeout: 30)
        let (live, served) = await (listed, catalog)
        let snapshot = served?["providers"][model.catalogNamespace] ?? .null
        let known = candidates.map { snapshot[$0] }.filter { $0.object != nil }

        let liveEntry = candidates.lazy.compactMap { id in
            live?.array.first { $0["id"].string?.trimmingCharacters(in: .whitespaces).lowercased() == id }
        }.first
        guard let liveEntry else { return known.first.map(CloudModelInfo.init(catalog:)) }
        var info = CloudModelInfo(live: liveEntry)
        // Only what the provider leaves out is filled: its explicit ["text"] stands.
        if info.inputs == nil {
            info.inputs = known.lazy.compactMap { CloudModelInfo.list($0["input"]) }.first { !$0.isEmpty }
        }
        info.contextWindow = known.lazy.compactMap { $0["context"].int }.first { $0 > 0 }
        return info
    }
}
