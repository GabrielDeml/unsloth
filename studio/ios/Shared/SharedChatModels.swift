// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A model the app's model list offers, as the app shares it with its
/// widgets: the id a chat names it by (the load id of a model on the server,
/// or a connection's `external::` id), its name in the list, and its kind.
struct SharedChatModel: Codable, Equatable {
    enum Kind: String, Codable {
        case server
        case fineTuned
        case cloud
    }

    var id: String
    var name: String
    var kind: Kind
}

/// The list kept in the App Group for the widgets. Without the group (a
/// build signed without it) nothing is kept or read.
enum SharedChatModels {
    static let limit = 50
    private static let key = "chatModels"

    private static var defaults: UserDefaults? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "UnslothAppGroup") as? String, !group.isEmpty,
              FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil else { return nil }
        return UserDefaults(suiteName: group)
    }

    static func read() -> [SharedChatModel] {
        guard let data = defaults?.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SharedChatModel].self, from: data)) ?? []
    }

    /// Keeps the first `limit` models; an empty list removes it. Returns
    /// whether what is kept changed.
    @discardableResult
    static func write(_ models: [SharedChatModel]) -> Bool {
        guard let defaults else { return false }
        let kept = Array(models.prefix(limit))
        guard kept != read() else { return false }
        if kept.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            guard let data = try? JSONEncoder().encode(kept) else { return false }
            defaults.set(data, forKey: key)
        }
        return true
    }

    /// unsloth://chat?model=…, a new chat with that model; with no model,
    /// a plain new chat.
    static func chatURL(modelID: String?) -> URL? {
        var components = URLComponents()
        components.scheme = "unsloth"
        components.host = "chat"
        if let modelID {
            // Ids hold slashes, colons, spaces and "%": everything else is encoded.
            components.percentEncodedQuery = "model=" + (modelID.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")
        }
        return components.url
    }

    /// What JavaScript's `encodeURIComponent` leaves as it is.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
    )
}
