// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Which model wrote a reply (`metadata.modelStamp`), in the web app's shape,
/// so a reply written on either side names its model on both.
struct ModelStamp: Equatable {
    /// The thread model id: a local model's path, or
    /// `external::<connection>::<model>` for a connection's model.
    var modelID: String
    var ggufVariant: String?
    var label: String?
    /// `local`, or the connection's provider type.
    var providerType: String?
    var providerName: String?

    init(modelID: String, ggufVariant: String? = nil, label: String? = nil, providerType: String?, providerName: String? = nil) {
        self.modelID = modelID
        self.ggufVariant = ggufVariant
        self.label = label
        self.providerType = providerType
        self.providerName = providerName
    }

    /// Read as the web app reads it: older replies only have their response
    /// details or context usage.
    init?(metadata: JSONValue) {
        let stamp = metadata["modelStamp"]
        let details = metadata["responseDetails"]
        func text(_ value: JSONValue) -> String? {
            guard let string = value.string, !string.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return string
        }
        guard let modelID = text(stamp["modelId"]) ?? text(details["modelId"])
            ?? text(metadata["contextUsage"]["modelId"]) else { return nil }
        self.modelID = modelID
        ggufVariant = text(stamp["ggufVariant"])
        label = text(stamp["label"]) ?? text(details["modelLabel"])
        providerType = text(stamp["providerType"]) ?? text(details["providerType"])
        providerName = text(stamp["providerName"]) ?? text(details["providerName"])
    }

    var payload: [String: Any] {
        var payload: [String: Any] = ["modelId": modelID]
        if let ggufVariant { payload["ggufVariant"] = ggufVariant }
        if let label { payload["label"] = label }
        if let providerType { payload["providerType"] = providerType }
        if let providerName { payload["providerName"] = providerName }
        return payload
    }

    /// The connection and model of an `external::` id.
    var external: (providerID: String, modelID: String)? {
        let pieces = modelID.components(separatedBy: "::")
        guard pieces.count == 3, pieces[0] == "external", !pieces[1].isEmpty else { return nil }
        return (pieces[1], pieces[2].removingPercentEncoding ?? pieces[2])
    }
}

extension GenerationStats {
    /// The generation speed worth showing, by the web app's rule: only when
    /// tokens were generated over a measured time. llama.cpp reports a zero
    /// time on turns that generated nothing.
    static func shownRate(_ timings: JSONValue) -> Double? {
        guard (timings["predicted_n"].double ?? 0) >= 1, (timings["predicted_ms"].double ?? 0) > 0,
              let rate = timings["predicted_per_second"].double, rate.isFinite, rate > 0 else { return nil }
        return rate
    }
}

extension ChatMessage {
    /// The answering model's name, as Response details and the web app's
    /// response model badge show it.
    func responseModelName(models: [LocalModel]) -> String? {
        if let answered = requestedModel?.answered { return answered }
        guard let stamp = modelStamp else { return nil }
        if let label = stamp.label { return label }
        if let external = stamp.external { return external.modelID }
        return models.first { $0.loadID == stamp.modelID }?.displayName ?? LocalModel.shortName(stamp.modelID)
    }

    /// The model asked for and the one that answered, when a provider
    /// routed the request to another (a dated version of an alias, say).
    /// Local replies are left out: the server names a model loaded from a
    /// path by its public id, which is not a different model.
    var requestedModel: (name: String, answered: String)? {
        guard let details = responseDetails, let requested = details["modelId"].string,
              let name = ModelStamp(modelID: requested, providerType: nil).external?.modelID,
              let answered = details["responseModelId"].string, !answered.isEmpty, name != answered else { return nil }
        return (name, answered)
    }

    /// When the reply finished, as the web app works it out: its response
    /// details, or the end of its stream timing. A stopped reply's timing is
    /// its last round, so that comes first for it.
    static func finishedAt(in metadata: JSONValue) -> Date? {
        let recorded = Date(milliseconds: metadata["responseDetails"]["finishedAt"].double)
        let timing = metadata["timing"]
        var streamEnd: Date?
        if let start = timing["streamStartTime"].double, let total = timing["totalStreamTime"].double {
            streamEnd = Date(milliseconds: start + total)
        }
        return metadata["incomplete"]["reason"].string != nil ? (streamEnd ?? recorded) : (recorded ?? streamEnd)
    }
}

/// Picks the llama.cpp-style timings that stand for a streamed reply, as the
/// web app does: the ones sent with the usage, else those of the last pass
/// that did not end in a tool call. A tool pass's timings describe that pass
/// alone, which makes the speed of a reply that used tools look absurd.
struct StreamTimings {
    private var passTimings: JSONValue = .null
    private var usageTimings: JSONValue?
    private var inToolPass = false
    private var passEnded = false

    var resolved: JSONValue { usageTimings ?? passTimings }

    mutating func consume(_ chunk: JSONValue) {
        let timings = chunk["timings"]
        let choice = chunk["choices"][0]
        let delta = choice["delta"]
        // Output after a finished pass starts the next one.
        if passEnded, delta.object?.values.contains(where: { !$0.isNull && $0 != .string("") }) == true {
            passTimings = .null
            inToolPass = false
            passEnded = false
        }
        if !delta["tool_calls"].array.isEmpty { inToolPass = true }
        let finish = choice["finish_reason"].string
        // llama.cpp and vLLM can end a tool pass with "stop".
        if inToolPass || finish == "tool_calls" || finish == "function_call" {
            passTimings = .null
        } else if !timings.isNull {
            passTimings = timings
        }
        if finish != nil {
            inToolPass = false
            passEnded = true
        }
        if !chunk["usage"].isNull {
            usageTimings = timings.isNull ? passTimings : timings
        }
    }
}
