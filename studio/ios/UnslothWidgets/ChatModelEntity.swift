// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AppIntents

/// A model the widget can open a chat with, from the list the app shares.
struct ChatModelEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Model"
    static let defaultQuery = ChatModelQuery()

    let id: String
    let name: String
    let kind: SharedChatModel.Kind

    init(_ model: SharedChatModel) {
        id = model.id
        name = model.name
        kind = model.kind
    }

    /// A model the app no longer lists (signed out, another server, or gone
    /// from the server) keeps a widget set up with it, named from its id.
    init(unlisted id: String) {
        self.id = id
        let external = "external::"
        if id.hasPrefix(external), let separator = id.dropFirst(external.count).range(of: "::") {
            let model = String(id[separator.upperBound...])
            name = model.removingPercentEncoding ?? model
            kind = .cloud
        } else {
            name = id.split(separator: "/").last.map(String.init) ?? id
            kind = .server
        }
    }

    var displayRepresentation: DisplayRepresentation {
        let subtitle: LocalizedStringResource = switch kind {
        case .server: "On this server"
        case .fineTuned: "Fine-tuned in Studio"
        case .cloud: "Cloud model"
        }
        return DisplayRepresentation(title: "\(name)", subtitle: subtitle)
    }
}

struct ChatModelQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ChatModelEntity] {
        let listed = SharedChatModels.read()
        return identifiers.map { id in
            listed.first { $0.id == id }.map(ChatModelEntity.init) ?? ChatModelEntity(unlisted: id)
        }
    }

    func suggestedEntities() async throws -> [ChatModelEntity] {
        SharedChatModels.read().map(ChatModelEntity.init)
    }
}

struct ModelChatConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Chat with a model"
    static let description = IntentDescription("Opens a new chat with the model you choose.")

    @Parameter(title: "Model")
    var model: ChatModelEntity?
}
