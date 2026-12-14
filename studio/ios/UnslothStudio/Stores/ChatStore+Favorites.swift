// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The models starred in the web app's model picker, which keeps them with
/// the account on the server: models on the server under `pinned` (a repo
/// id, or "repo::quant" for one GGUF quantization) and connection models
/// under `connected`, by their `external::` id. Newest first.
struct ModelFavorites: Equatable {
    var pinned: [String]
    var connected: [String]

    init(json: JSONValue) {
        pinned = json["pinned"].stringArray
        connected = json["connected"].stringArray
    }

    /// The position of the first star that covers the model: its own, or
    /// one of its quantizations'.
    func rank(of loadID: String) -> Int? {
        pinned.firstIndex { Self.pin($0, covers: loadID) }
    }

    /// Hub ids match ignoring case; a local path keeps its case, as in the
    /// web app (`pinCoversId`).
    static func pin(_ key: String, covers id: String) -> Bool {
        let local = isLocalPath(id)
        let base = fold(id, local: local)
        let pin = fold(key, local: local)
        return pin == base || pin.hasPrefix(base + "::")
    }

    private static func fold(_ id: String, local: Bool) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return local ? trimmed : trimmed.lowercased()
    }

    /// The web app's `looksLikeLocalPath`.
    private static func isLocalPath(_ id: String) -> Bool {
        id.trimmingCharacters(in: .whitespacesAndNewlines).range(
            of: #"^(?:[\\/]|\.{1,2}(?:$|[\\/])|~(?:$|[\\/])|~[^\\/]+[\\/]|[A-Za-z]:)"#,
            options: .regularExpression
        ) != nil
    }
}

extension ChatStore {
    // MARK: Favorite models

    private static let favoritesPath = "/api/settings/pinned-models"

    /// Quiet on failure: a server without favorites keeps the stars hidden.
    func refreshFavorites() async {
        let session = self.session
        guard let json = try? await api.send("GET", Self.favoritesPath), json.object != nil,
              session == self.session else { return }
        modelFavorites = ModelFavorites(json: json)
        shareModelChoices()
    }

    func isFavorite(_ model: LocalModel) -> Bool {
        modelFavorites?.rank(of: model.loadID) != nil
    }

    func isFavorite(_ modelID: String, in connection: ProviderConnection) -> Bool {
        modelFavorites?.connected.contains(CloudModel.threadModelID(providerID: connection.id, modelID: modelID)) ?? false
    }

    /// Stars or unstars a model on the server, as the web app's picker
    /// does: unstarring also drops the stars of its quantizations. Returns
    /// an error message when the change was not saved.
    func toggleFavorite(_ model: LocalModel) async -> String? {
        let starring = !isFavorite(model)
        return await editFavorites(\.pinned, field: "pinned") { pins in
            let covered = { (pin: String) in ModelFavorites.pin(pin, covers: model.loadID) }
            if !starring { return pins.filter { !covered($0) } }
            return pins.contains(where: covered) ? pins : [model.loadID] + pins
        }
    }

    func toggleFavorite(_ modelID: String, in connection: ProviderConnection) async -> String? {
        let id = CloudModel.threadModelID(providerID: connection.id, modelID: modelID)
        let starring = !isFavorite(modelID, in: connection)
        return await editFavorites(\.connected, field: "connected") { pins in
            let others = pins.filter { $0 != id }
            return starring ? [id] + others : others
        }
    }

    /// Shows the change at once, then applies it to the list the server
    /// holds now, so stars added meanwhile in the web app are kept. Changes
    /// are sent one after another, so a quick second star cannot overwrite
    /// the first.
    private func editFavorites(
        _ list: WritableKeyPath<ModelFavorites, [String]>, field: String, edit: @escaping ([String]) -> [String]
    ) async -> String? {
        guard var shown = modelFavorites else { return nil }
        let session = self.session
        shown[keyPath: list] = edit(shown[keyPath: list])
        modelFavorites = shown
        let previous = favoritesWrite
        let write = Task { () -> Result<ModelFavorites, Error> in
            _ = await previous?.value
            guard session == self.session else { return .failure(CancellationError()) }
            do {
                let current = ModelFavorites(json: try await api.send("GET", Self.favoritesPath))
                let saved = try await api.send("PUT", Self.favoritesPath, body: [field: edit(current[keyPath: list])])
                return .success(ModelFavorites(json: saved))
            } catch {
                return .failure(error)
            }
        }
        favoritesWrite = write
        let result = await write.value
        guard session == self.session else { return nil }
        switch result {
        case .success(let saved):
            // A later change still on its way keeps showing until it is saved.
            if favoritesWrite == write {
                modelFavorites = saved
                shareModelChoices()
            }
            return nil
        case .failure(let error):
            if favoritesWrite == write { await refreshFavorites() }
            return report(error)
        }
    }
}
