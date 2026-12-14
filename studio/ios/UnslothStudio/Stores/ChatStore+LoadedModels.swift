// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Choosing which model answers when the server keeps several loaded at
/// once (Full Studio's "Keep multiple models loaded"). The choice is kept
/// the way a cloud model is: it stays for new chats, and opening a chat
/// switches to the loaded model it was last used with. With one model
/// loaded and none picked none of this applies.
extension ChatStore {
    /// The models the server keeps loaded, the one `status` describes first.
    var loadedModels: [LoadedModel] { status?.servingModels ?? [] }

    /// Whether more than one model is loaded, so the model list offers a choice.
    var choosesAmongLoadedModels: Bool { loadedModels.count > 1 }

    /// Whether the server keeps a model loaded from here beside the others
    /// (Full Studio's "Keep multiple models loaded" is "When they fit" or
    /// "Always"). Nil when the server does not report the setting.
    var keepsModelsLoaded: Bool? { status?.multiModelMode.map { $0 != "off" } }

    /// Turns "Keep multiple models loaded" on or off for the whole server,
    /// as in Full Studio's Settings. Returns an error message when it was
    /// not saved; only the server's owner may change it.
    @discardableResult
    func setKeepsModelsLoaded(_ keep: Bool) async -> String? {
        var failure: String?
        do {
            // The on/off form, so turning it on keeps an "Always" chosen in
            // Full Studio. Turning it off makes the server unload the idle
            // kept models, which the status shows as they go.
            try await api.send("PUT", "/api/settings/multi-model", body: ["enabled": keep], timeout: 20)
        } catch {
            failure = report(error)
        }
        await refreshStatus()
        return failure
    }

    /// The loaded model that answers, when one was picked or there is a
    /// choice: the one picked while it stays loaded, also when it is the
    /// last one (the server's active model was unloaded beside it), else
    /// the server's active model.
    var answeringLoadedModel: LoadedModel? {
        let loaded = loadedModels
        if let choice = loadedChoice, let match = loaded.first(where: { $0.isSame(as: choice) }) { return match }
        return loaded.count > 1 ? loaded.first : nil
    }

    /// The name a request gives the picked model so the server answers
    /// with it, as the web app names it: what it was loaded from.
    var chosenLoadedCheckpoint: String? {
        guard loadedChoice != nil else { return nil }
        return answeringLoadedModel?.checkpoint
    }

    /// Whether `status` (context window, vision, thinking, tools) is the
    /// answering model's. Briefly false while a newly picked model's status
    /// is read.
    var statusDescribesAnsweringModel: Bool {
        guard let answering = answeringLoadedModel else { return true }
        return status?.servingModels.first?.isSame(as: answering) == true
    }

    /// The loaded model a chat saved with this id and quantization used,
    /// when there is a choice.
    func loadedModel(answering modelID: String, variant: String?) -> LoadedModel? {
        let loaded = loadedModels
        guard loaded.count > 1, !modelID.isEmpty else { return nil }
        let matches = loaded.filter { $0.answers(to: modelID, variant: variant) }
        if let answering = answeringLoadedModel, matches.contains(where: { $0.isSame(as: answering) }) {
            return answering
        }
        return matches.first
    }

    /// The loaded model a downloaded model's row stands for, when there is a choice.
    func loadedModel(for model: LocalModel) -> LoadedModel? {
        loadedModel(answering: model.loadID, variant: nil)
    }

    /// The name shown for a loaded model.
    func title(of loaded: LoadedModel) -> String {
        if let match = models.first(where: { Self.sameModel($0.loadID, loaded.loadID) || $0.loadID == loaded.checkpoint }) {
            return match.displayName
        }
        if let status, status.servingModels.first == loaded, let name = status.displayName, !name.isEmpty {
            return name
        }
        return LocalModel.shortName(loaded.name)
    }

    /// Answers with this loaded model from now on, as picked in the model
    /// list, and saves it to the open chat.
    func useLoadedModel(_ loaded: LoadedModel) async {
        let answers = cloudModel == nil && answeringLoadedModel?.isSame(as: loaded) == true
        guard !answers else { return }
        stop()
        selectCloudModel(nil)
        loadedChoice = loaded
        if let currentThreadID { rememberModel(inThread: currentThreadID) }
        await refreshStatus()
    }

    /// Switches to the loaded model a chat being opened was last used with.
    func switchLoadedModel(to loaded: LoadedModel) {
        guard answeringLoadedModel?.isSame(as: loaded) != true else { return }
        loadedChoice = loaded
        Task { await refreshStatus() }
    }

    /// After a load: a model loaded beside others is the one that answers.
    func answer(with model: LocalModel, variant: String?) async {
        guard let loaded = loadedModel(answering: model.loadID, variant: variant),
              answeringLoadedModel?.isSame(as: loaded) != true else { return }
        loadedChoice = loaded
        await refreshStatus()
    }

    /// Keeps the choice while its model is still loaded; otherwise the
    /// server's active model answers again. The server does not make a kept
    /// model the active one when the active one is unloaded, so with none
    /// active the first model still loaded is chosen. Returns whether the
    /// status has to be read again for it.
    func settleLoadedChoice() -> Bool {
        let loaded = loadedModels
        if let choice = loadedChoice {
            // The server's current name for it, after a second quantization
            // of its repo was loaded or unloaded.
            let match = loaded.first(where: { $0.isSame(as: choice) })
            if match != choice { loadedChoice = match }
        }
        guard loadedChoice == nil, let status, !status.hasModel, status.loading.isEmpty,
              let first = loaded.first else { return false }
        loadedChoice = first
        return true
    }

    /// Reads the chosen model's status when `status` is still another
    /// model's, so a request carries the answering model's context window,
    /// vision, thinking and tools. A failed read is tried once more.
    func readAnsweringModelStatus() async {
        for _ in 0..<2 where cloudModel == nil && !statusDescribesAnsweringModel {
            await refreshStatus()
        }
    }
}
