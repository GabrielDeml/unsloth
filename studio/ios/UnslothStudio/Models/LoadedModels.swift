// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A model the server keeps in memory, as `/api/inference/status` lists it
/// (`serving`, `serving_checkpoints`, `serving_quants`). A server set to keep
/// several models loaded lists more than one; the first is the one the
/// status describes.
struct LoadedModel: Equatable, Identifiable {
    /// The id the server serves it under.
    var name: String
    /// What it was loaded from. Requests name it this way to reach it, as
    /// the web app does; a second quantization of a loaded repo is listed
    /// as `repo:QUANT`.
    var checkpoint: String
    var quant: String?

    var id: String { checkpoint }

    /// The load id the web app saves on a chat, without a `:QUANT` the
    /// server added to tell two quantizations of one repo apart.
    var loadID: String {
        guard let quant, !quant.isEmpty, checkpoint.count > quant.count + 1,
              checkpoint.lowercased().hasSuffix(":" + quant.lowercased()) else { return checkpoint }
        return String(checkpoint.dropLast(quant.count + 1))
    }

    /// Whether `other` is this model, also after the server renamed it
    /// because a second quantization of its repo was loaded or unloaded.
    func isSame(as other: LoadedModel) -> Bool {
        if checkpoint == other.checkpoint { return true }
        guard ChatStore.sameModel(loadID, other.loadID) else { return false }
        guard let quant, let otherQuant = other.quant else { return quant == nil && other.quant == nil }
        return quant.caseInsensitiveCompare(otherQuant) == .orderedSame
    }

    /// Whether a chat saved with this model id and quantization used it.
    func answers(to modelID: String, variant: String?) -> Bool {
        guard [loadID, checkpoint, name].contains(where: { ChatStore.sameModel($0, modelID) }) else { return false }
        guard let variant, let quant else { return true }
        return variant.caseInsensitiveCompare(quant) == .orderedSame
    }

    /// Every model the status lists as loaded, in its order. Empty when the
    /// server does not report them (older servers).
    static func list(in json: JSONValue, activeModel: String?, activeQuant: String?) -> [LoadedModel] {
        let names = json["serving"].array
        let checkpoints = json["serving_checkpoints"].array
        let quants = json["serving_quants"].array
        return names.indices.compactMap { index -> LoadedModel? in
            guard let name = names[index].string, !name.isEmpty else { return nil }
            let checkpoint = index < checkpoints.count ? checkpoints[index].string : nil
            let listedQuant = index < quants.count ? quants[index].string : nil
            // As in the web app: the active model's quantization stands in
            // when the list does not give one.
            let quant = listedQuant ?? (name == activeModel ? activeQuant : nil)
            return LoadedModel(name: name, checkpoint: checkpoint.flatMap { $0.isEmpty ? nil : $0 } ?? name, quant: quant)
        }
    }
}
