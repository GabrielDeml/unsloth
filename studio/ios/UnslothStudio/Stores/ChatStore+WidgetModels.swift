// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import WidgetKit

/// A model the model list offers, found by the id a chat names it with.
enum ModelChoice {
    case server(LocalModel)
    case cloud(String, in: ProviderConnection)
}

/// The models the Lock Screen widget can open a chat with, and opening one
/// from its unsloth://chat?model= link.
extension ChatStore {
    /// What the model list offers, in its order: favorites, the models on
    /// the server, the fine-tunes, then each connection's models.
    var modelChoices: [SharedChatModel] {
        func server(_ model: LocalModel) -> SharedChatModel {
            SharedChatModel(id: model.loadID, name: model.displayName, kind: model.isFineTuned ? .fineTuned : .server)
        }
        func cloud(_ model: String, in connection: ProviderConnection) -> SharedChatModel {
            SharedChatModel(id: CloudModel.threadModelID(providerID: connection.id, modelID: model), name: model, kind: .cloud)
        }
        var choices: [SharedChatModel] = []
        if let favorites = modelFavorites {
            choices += models.enumerated()
                .compactMap { index, model in favorites.rank(of: model.loadID).map { (model, $0, index) } }
                .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
                .map { server($0.0) }
            choices += favorites.connected.compactMap { id in
                guard let target = CloudModel.parseThreadModelID(id),
                      let connection = connections.first(where: {
                          $0.id == target.providerID && $0.models.contains(target.modelID)
                      }) else { return nil }
                return cloud(target.modelID, in: connection)
            }
        }
        choices += models.filter { !$0.isFineTuned && !isFavorite($0) }.map(server)
        choices += models.filter { $0.isFineTuned && !isFavorite($0) }.map(server)
        for connection in connections {
            choices += connection.models.filter { !isFavorite($0, in: connection) }.map { cloud($0, in: connection) }
        }
        return choices
    }

    /// Gives the widgets the list as it is now; after a reset that is none.
    func shareModelChoices() {
        guard SharedChatModels.write(modelChoices) else { return }
        WidgetCenter.shared.reloadAllTimelines()
    }

    func modelChoice(id: String) -> ModelChoice? {
        if let target = CloudModel.parseThreadModelID(id) {
            return connections.first { $0.id == target.providerID && $0.models.contains(target.modelID) }
                .map { .cloud(target.modelID, in: $0) }
        }
        return models.first { Self.sameModel($0.loadID, id) }.map(ModelChoice.server)
    }

    /// Makes a model the one that answers, as tapping its row in the model
    /// list does: a model in memory is used, another model on the server is
    /// loaded in place of the one in memory, a connection's model is chosen.
    /// Returns false when that has to happen in the model list: while
    /// another model loads, or to choose among several quantizations.
    func choose(_ choice: ModelChoice) async -> Bool {
        guard loadProgress == nil else { return false }
        switch choice {
        case .cloud(let model, let connection):
            if !isSelected(model, in: connection) { select(model, in: connection) }
        case .server(let model):
            if let loaded = loadedModel(for: model) {
                await useLoadedModel(loaded)
            } else if status?.isServing(model) == true {
                useServerModel()
            } else {
                var variant: String?
                if model.requiresVariant {
                    let variants = await downloadedVariants(of: model)
                    guard variants.count <= 1 else { return false }
                    variant = variants.first?.quant
                }
                await load(model, variant: variant)
            }
        }
        return true
    }
}
