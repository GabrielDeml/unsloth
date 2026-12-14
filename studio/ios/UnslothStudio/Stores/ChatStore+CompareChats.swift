// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Compare chats, made in the web app: two chats sharing a pair id, one per
/// model. The phone shows one side at a time and can switch to the other.
extension ChatStore {
    /// Both sides of the open compare chat, left first as in the web app;
    /// nil when the open chat is not one or its other side is gone.
    var openComparePanes: [ChatThread]? {
        guard let pairID = currentThread?.pairID else { return nil }
        let panes = threads.filter { $0.pairID == pairID }.sorted {
            (Self.compareSide($0), $0.createdAt, $0.id) < (Self.compareSide($1), $1.createdAt, $1.id)
        }
        return panes.count > 1 ? panes : nil
    }

    /// The name of a side: its model, or what the web app calls it when
    /// both sides share a model (a fine-tune against its base).
    func comparePaneTitle(_ pane: ChatThread, in panes: [ChatThread]) -> String {
        switch pane.modelType {
        case "base": return "Base model"
        case "lora": return "Fine-tuned"
        default: break
        }
        let name = compareModelName(pane.modelID)
        guard name.isEmpty || panes.filter({ compareModelName($0.modelID) == name }).count > 1 else { return name }
        return "Model \((panes.firstIndex(of: pane) ?? 0) + 1)"
    }

    private func compareModelName(_ id: String) -> String {
        if let cloud = CloudModel.parseThreadModelID(id) { return LocalModel.shortName(cloud.modelID) }
        if let model = models.first(where: { Self.sameModel($0.loadID, id) }) {
            return InferenceStatus.trimSuffix(model.displayName)
        }
        return id.isEmpty ? "" : LocalModel.shortName(id)
    }

    private static func compareSide(_ pane: ChatThread) -> Int {
        switch pane.modelType {
        case "base", "model1": return 0
        case "lora", "model2": return 1
        default: return 2
        }
    }
}
