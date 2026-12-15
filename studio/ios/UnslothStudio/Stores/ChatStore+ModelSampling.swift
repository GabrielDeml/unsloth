// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// What the model in use recommends, following thinking on or off for Qwen
/// as the web app does, and the sampling saved for a local model (the web
/// app's "Save settings" and "Forget settings" under its sampling).
extension ChatStore {
    // MARK: Recommended values

    /// The model's recommendation for `key`, `nil` where it names none or
    /// names one out of range.
    func recommendedSampling(_ key: SamplingKey) -> Double? {
        var value = status?.recommendedSampling[key.requestField].double
        if let cloudModel, cloudModel.runsLlama {
            // What the engine uses where a reply sets nothing.
            value = Self.qwenThinkingSampling(model: cloudModel.modelID, thinking: thinkingEnabled, variant: nil)?[key]
        } else if cloudModel == nil, let status, status.supportsReasoning, let model = modelRecord?.id,
           let qwen = Self.qwenThinkingSampling(
               model: model, thinking: status.reasoningAlwaysOn || thinkingEnabled, variant: status.ggufVariant
           ) {
            value = qwen[key] ?? value
        }
        return value.flatMap { key.bounds.contains($0) && !(key == .topK && $0 < 0) ? $0 : nil }
    }

    /// Qwen's sampling for thinking on and off (`resolveQwenThinkingParams`
    /// in the web app, `_QWEN3_THINKING_SAMPLING` on the server); `nil` for
    /// other models.
    nonisolated static func qwenThinkingSampling(model: String, thinking: Bool, variant: String?) -> [SamplingKey: Double]? {
        var id = model
        let manifest = "ollama-manifest:"
        if id.hasPrefix(manifest) {
            let ref = String(id.dropFirst(manifest.count))
            id = ref.removingPercentEncoding ?? ref
        }
        let name = id.lowercased()
        func matches(_ text: String, _ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        if matches(name, #"(?:^|[^a-z0-9])qwen4(?:$|[^a-z0-9])"#) {
            let lowBit = #"(?i)(?:^|[-_./\\:\s])(?:ud-)?(?:iq1_s|iq1_m|iq2_xxs)(?:$|[-_.\s])"#
            let smallQuant = matches(variant ?? "", lowBit) || matches(name, lowBit)
            return [
                .temperature: thinking ? 1 : 0.7,
                .topP: thinking ? 0.95 : 0.8,
                .topK: 20,
                .minP: smallQuant ? 0.01 : 0,
                .presencePenalty: thinking && !smallQuant ? 0 : 1.5,
            ]
        }
        guard name.contains("qwen3") else { return nil }
        var values: [SamplingKey: Double] = thinking
            ? [.temperature: 0.6, .topP: 0.95, .topK: 20, .minP: 0]
            : [.temperature: 0.7, .topP: 0.8, .topK: 20, .minP: 0]
        if matches(name, #"(?:^|[^a-z0-9])qwen3\.(?:5|6|8)(?:$|[^a-z0-9])"#) { values[.presencePenalty] = 1.5 }
        return values
    }

    // MARK: Saved for the model

    /// The local model whose sampling can be saved, under the id the web app
    /// saves it with: its repo id, without the quantization.
    var samplingModelID: String? {
        guard cloudModel == nil, let record = modelRecord else { return nil }
        if let variant = record.variant, record.id.lowercased().hasSuffix(":" + variant.lowercased()) {
            return String(record.id.dropLast(variant.count + 1))
        }
        return record.id
    }

    /// The values the open chat's next reply uses, as the web app saves
    /// them: Min P only when chosen, the server picks it otherwise. The
    /// server fills a value the reply leaves out from `saved` first.
    func samplingInUse(saved: [SamplingKey: Double]?) -> [SamplingKey: Double] {
        let resolved = openChatSettings
        var values: [SamplingKey: Double] = [:]
        for key in SamplingKey.allCases {
            if let own = resolved.sampling[key] ?? saved?[key] {
                values[key] = own
            } else if key == .repetitionPenalty {
                // Not part of a model's recommendation.
                values[key] = 1
            } else if key != .minP {
                values[key] = recommendedSampling(key) ?? ChatPreset.defaults[key.rawValue]?.double
            }
        }
        return values
    }

    /// What the server keeps for the model; `nil` when nothing is saved.
    func savedModelSampling(_ modelID: String) async throws -> [SamplingKey: Double]? {
        let json = try await api.send(
            "GET", "/api/settings/model-sampling-defaults",
            query: [URLQueryItem(name: "model_id", value: modelID)], timeout: 20
        )
        return Self.savedSampling(in: json["resolved"])
    }

    /// Saves `values` for the model as the web app does: on the server, and
    /// in what the account remembers for the model. Returns what the server
    /// keeps.
    func saveModelSampling(_ values: [SamplingKey: Double], for modelID: String) async throws -> [SamplingKey: Double]? {
        let session = self.session
        let json = try await api.send("PUT", "/api/settings/model-sampling-defaults", body: [
            "model_id": modelID,
            "sampling": Self.apiSampling(values),
        ], timeout: 20)
        guard session == self.session else { throw CancellationError() }
        let saved = Self.savedSampling(in: json["resolved"])

        var remembered: [String: Any] = [:]
        for key in SamplingKey.allCases where key != .minP {
            if let value = values[key] { remembered[key.rawValue] = value }
        }
        remembered["minPMode"] = values[.minP] == nil ? "server-default" : "custom"
        if let minP = values[.minP] ?? recommendedSampling(.minP) ?? ChatPreset.defaults["minP"]?.double {
            remembered["minP"] = minP
        }
        // Best effort: the server already uses the saved values.
        if let answer = try? await api.send(
            "PUT", "/api/chat/settings", body: ["inferenceParamsByModel": [modelID: remembered]], timeout: 20
        ), session == self.session {
            accountChatDefaults = AccountChatDefaults(json: answer["settings"])
        }
        return saved
    }

    /// Forgets the model's saved sampling as the web app does. What the
    /// account remembers for the model goes too, except values changed
    /// since they were saved.
    func forgetModelSampling(_ forgotten: [SamplingKey: Double]?, for modelID: String) async throws {
        let session = self.session
        _ = try await api.send("PUT", "/api/settings/model-sampling-defaults", body: [
            "model_id": modelID,
            "sampling": Self.apiSampling([:]),
        ], timeout: 20)
        guard session == self.session else { throw CancellationError() }

        var keys = SamplingKey.allCases.map(\.rawValue) + ["minPMode"]
        let row = accountChatDefaults.settings["inferenceParamsByModel"][modelID]
        if let forgotten, row.object != nil {
            // A save leaves Min P out when the server picks it.
            let savedMode = forgotten[.minP] == nil ? "server-default" : "custom"
            let minPMoved = (row["minPMode"].string.map { $0 != savedMode } ?? false)
                || (savedMode == "custom" && row["minP"].double.map { $0 != forgotten[.minP] } ?? false)
            keys.removeAll { key in
                if key == "minP" || key == "minPMode" { return minPMoved }
                guard let sampling = SamplingKey(rawValue: key), let was = forgotten[sampling],
                      let now = row[key].double else { return false }
                return now != was
            }
        }
        if let answer = try? await api.send(
            "PUT", "/api/chat/settings", body: ["forgetInferenceParamsByModel": [modelID: keys]], timeout: 20
        ), session == self.session {
            accountChatDefaults = AccountChatDefaults(json: answer["settings"])
        }
    }

    /// Whether two sets of saved values are the same, as the web app compares them.
    nonisolated static func sameSampling(_ lhs: [SamplingKey: Double], _ rhs: [SamplingKey: Double]) -> Bool {
        SamplingKey.allCases.allSatisfy { key in
            switch (lhs[key], rhs[key]) {
            case (nil, nil): return true
            case let (left?, right?): return abs(left - right) <= 1e-9
            default: return false
            }
        }
    }

    private nonisolated static func savedSampling(in json: JSONValue) -> [SamplingKey: Double]? {
        var values: [SamplingKey: Double] = [:]
        for key in SamplingKey.allCases {
            if let value = json[key.requestField].double, value.isFinite { values[key] = value }
        }
        return values.isEmpty ? nil : values
    }

    /// Every field, null where unset: all null forgets the model.
    private nonisolated static func apiSampling(_ values: [SamplingKey: Double]) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: SamplingKey.allCases.map { key in
            (key.requestField, values[key].map { $0 as Any } ?? NSNull())
        })
    }
}
