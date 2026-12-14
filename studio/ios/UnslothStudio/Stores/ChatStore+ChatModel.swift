// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The model a chat was last used with, when it is on the server but not
/// loaded. Loading evicts the model every other chat on the server is using,
/// so it is offered with a one-tap Load instead of happening on open.
struct ChatModelHint: Equatable {
    var threadID: String
    var modelID: String
    var variant: String?
}

/// A model load or unload the server refused because chats are still
/// writing replies on it; confirming stops them and tries again.
struct ModelSwapConfirmation: Identifiable, Equatable {
    enum Action: Equatable {
        case load(LocalModel, variant: String?, options: LoadOptions? = nil)
        /// One of several models kept loaded, or `nil` for the active one.
        case unload(LoadedModel?)
    }

    let id = UUID()
    var action: Action
    var running: Int
    /// The model an unload stops replies on.
    var modelName: String?

    var title: String { running == 1 ? "Stop the reply in progress?" : "Stop \(running) replies in progress?" }

    var message: String {
        let what = running == 1 ? "A chat is still writing a reply" : "\(running) chats are still writing replies"
        let stops = running == 1 ? "stops it where it is" : "stops them where they are"
        switch action {
        case .load: return "\(what) with the model on the server. Loading another model \(stops)."
        case .unload: return "\(what) with \(modelName ?? "this model"). Unloading it \(stops)."
        }
    }

    var confirmTitle: String {
        switch action {
        case .load: return "Stop and load"
        case .unload: return "Stop and unload"
        }
    }
}

extension ChatStore {
    // MARK: The chat's model

    /// The id the web app stores on a chat for the model in use, and its
    /// quantization: a connection's `external::` id, or the load id of the
    /// model on the server.
    var modelRecord: (id: String, variant: String?)? {
        if let cloudModel { return (cloudModel.id, nil) }
        if let answering = answeringLoadedModel { return (answering.loadID, answering.quant) }
        guard let status, status.hasModel else { return nil }
        let id = status.modelIdentifier ?? status.activeModel ?? ""
        return id.isEmpty ? nil : (id, status.ggufVariant)
    }

    /// Switches to the model a chat was last used with when that is free: a
    /// cloud model of an enabled connection, or the model already loaded.
    /// Any other model on the server is offered as a hint, never loaded.
    func restoreModel(for thread: ChatThread) {
        modelHint = nil
        let id = thread.modelID
        guard !id.isEmpty else { return }
        // Only when it can answer now; otherwise the selection stays.
        if id.hasPrefix(OnDeviceModels.idPrefix) {
            if cloudModel?.id != id, let model = OnDeviceModels.availableModel(id: id) { selectCloudModel(model) }
            return
        }
        if let target = CloudModel.parseThreadModelID(id) {
            guard cloudModel?.id != id,
                  let connection = connections.first(where: {
                      $0.id == target.providerID && $0.models.contains(target.modelID)
                  }) else { return }
            adoptCloudModel(target.modelID, in: connection)
        } else if let loaded = loadedModel(answering: id, variant: thread.modelGgufVariant) {
            // Already in memory beside others: answers with no reload.
            if cloudModel != nil { selectCloudModel(nil) }
            switchLoadedModel(to: loaded)
        } else if isServing(modelID: id, variant: thread.modelGgufVariant) {
            if cloudModel != nil { selectCloudModel(nil) }
        } else {
            modelHint = ChatModelHint(threadID: thread.id, modelID: id, variant: thread.modelGgufVariant)
        }
    }

    /// Whether the model the phone sends replies to is this one.
    func isServing(modelID: String, variant: String?) -> Bool {
        guard let status, status.hasModel else { return false }
        let served = [status.modelIdentifier, status.activeModel].compactMap { $0 }
        guard served.contains(where: { Self.sameModel($0, modelID) }) else { return false }
        guard let variant, let loaded = status.ggufVariant else { return true }
        return variant.caseInsensitiveCompare(loaded) == .orderedSame
    }

    /// Ollama, connection and file-path ids are compared exactly; Hugging
    /// Face repo ids ignore case, as in the web app.
    nonisolated static func sameModel(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        func isOpaque(_ id: String) -> Bool {
            id.hasPrefix("external::") || id.hasPrefix("ollama") || id.hasPrefix("/") || id.hasPrefix(OnDeviceModels.idPrefix)
        }
        guard !isOpaque(lhs), !isOpaque(rhs) else { return false }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    /// The open chat's hint and the model it names, while it still applies.
    var openChatModelHint: (hint: ChatModelHint, model: LocalModel)? {
        guard let hint = modelHint, hint.threadID == currentThreadID, loadProgress == nil,
              !isServing(modelID: hint.modelID, variant: hint.variant),
              let model = models.first(where: { Self.sameModel($0.loadID, hint.modelID) }) else { return nil }
        return (hint, model)
    }

    /// Loads the open chat's last model. Returns false when its
    /// quantization has to be chosen in the model list first.
    func loadHintedModel() async -> Bool {
        guard let (hint, model) = openChatModelHint else { return true }
        // Loaded beside others since the chat was opened: no load needed.
        if let loaded = loadedModel(answering: hint.modelID, variant: hint.variant) {
            await useLoadedModel(loaded)
            return true
        }
        var variant = model.requiresVariant ? hint.variant : nil
        if model.requiresVariant, variant == nil {
            let variants = await downloadedVariants(of: model)
            guard variants.count <= 1 else { return false }
            variant = variants.first?.quant
        }
        await load(model, variant: variant)
        return true
    }

    func dismissModelHint() {
        modelHint = nil
    }

    /// The open chat's cloud model when no connection offers it any more, and
    /// why, in the web app's words: "no longer offered" when the connection
    /// or the model is gone, "not enabled" when it is only switched off.
    var openChatUnofferedCloudModel: (model: String, note: String)? {
        guard let saved = savedConnections, let thread = currentThread,
              let target = CloudModel.parseThreadModelID(thread.modelID),
              !connections.contains(where: { $0.id == target.providerID && $0.models.contains(target.modelID) })
        else { return nil }
        let connection = saved.first { $0.id == target.providerID }
        // An empty catalog is unknown, as in the web app.
        let dropped = connection.map {
            !$0.availableModels.isEmpty && !$0.availableModels.contains(target.modelID)
        } ?? true
        let state = dropped ? "no longer offered" : "not enabled"
        let note = connection.map { "\($0.name) · \(state)" } ?? state.prefix(1).uppercased() + state.dropFirst()
        return (LocalModel.shortName(target.modelID), note)
    }

    /// Saves the model in use to a chat, as the web app does when a model is
    /// picked inside a chat or a reply is sent with another one, so the chat
    /// reopens with it on every device.
    func rememberModel(inThread threadID: String) {
        guard let record = modelRecord,
              let index = threads.firstIndex(where: { $0.id == threadID }),
              threads[index].pairID == nil else { return }
        let thread = threads[index]
        let changed = thread.modelID != record.id
            || (record.variant != nil && record.variant != thread.modelGgufVariant)
        guard changed else { return }
        threads[index].modelID = record.id
        threads[index].modelGgufVariant = record.variant
        if modelHint?.threadID == threadID { modelHint = nil }
        let session = self.session
        let body: [String: Any] = ["modelId": record.id, "modelGgufVariant": record.variant ?? NSNull()]
        Task {
            await waitUntilCreated(threadID)
            guard session == self.session, !deletedThreadIDs.contains(threadID) else { return }
            // Best effort, as in the web app: the next reply saves it again.
            _ = try? await api.send("PATCH", "/api/chat/threads/\(Self.pathComponent(threadID))", body: body)
        }
    }

    // MARK: Context usage

    /// How full the model's context was after the open chat's latest reply,
    /// when the model's window is known: from the server for its own model,
    /// from the server's model catalog for a cloud model.
    var openChatContextUsage: (used: Int, window: Int)? {
        if let cloudModel {
            guard let window = cloudModel.contextWindow, window > 0,
                  let usage = messages.last(where: { $0.role == .assistant && $0.contextUsage != nil })?.contextUsage,
                  usage.modelID == cloudModel.id, usage.usedTokens <= window else { return nil }
            return (usage.usedTokens, window)
        }
        guard let status, status.hasModel, statusDescribesAnsweringModel,
              let window = status.contextLength, window > 0,
              let usage = messages.last(where: { $0.role == .assistant && $0.contextUsage != nil })?.contextUsage,
              usage.usedTokens <= window else { return nil }
        // Figures from another model count tokens differently.
        if let model = usage.modelID {
            let served = [status.modelIdentifier, status.activeModel, answeringLoadedModel?.loadID].compactMap { $0 }
            guard served.contains(where: { Self.sameModel($0, model) }) else { return nil }
        }
        return (usage.usedTokens, window)
    }

    // MARK: Chats replying during a model change

    /// How many chats the server says a load or unload would stop, when that
    /// is why it refused.
    static func repliesBlockingSwap(_ error: Error) -> Int? {
        guard case APIError.server(409, let message) = error,
              message.contains("force_cancel_active") else { return nil }
        // "Loading … would stop 2 chats that are still generating. …"
        let words = message.split(separator: " ")
        if let index = words.firstIndex(of: "stop"), index + 1 < words.count, let count = Int(words[index + 1]) {
            return count
        }
        return 1
    }

    /// Stops the replies in progress and retries the refused load or unload.
    /// Returns an error message when it still did not work.
    @discardableResult
    func confirmModelSwap(_ confirmation: ModelSwapConfirmation) async -> String? {
        swapConfirmation = nil
        switch confirmation.action {
        case .load(let model, let variant, let options):
            return await load(model, variant: variant, options: options, stoppingReplies: true)
        case .unload(let loaded):
            return await unloadActiveModel(loaded, stoppingReplies: true)
        }
    }
}

extension ChatStore {
    // MARK: Context records

    /// Stores how full the context was and any shortening of older turns on
    /// a finished reply, under the web app's metadata keys.
    func applyContextRecords(of reply: ReplyFollower, to message: inout ChatMessage) {
        let accumulator = reply.accumulator
        let modelID = reply.modelID ?? threads.first { $0.id == reply.threadID }?.modelID
        if let usage = ContextUsage(usage: accumulator.usage, timings: accumulator.timings, modelID: modelID) {
            message.contextUsage = usage
        }
        if let truncation = accumulator.truncation { message.contextTruncation = truncation }
        if !accumulator.compactionMarkers.isEmpty { message.compactionMarkers = .array(accumulator.compactionMarkers) }
    }

    /// The messages a "context shortened" divider goes above: the question
    /// whose reply first left older turns out, and each later reply that cut
    /// further back.
    var compactionNotices: [String: JSONValue] {
        var notices: [String: JSONValue] = [:]
        var boundary = 0
        var previous: ChatMessage?
        for message in messages {
            defer { previous = message }
            guard message.role == .assistant, let truncation = message.contextTruncation else { continue }
            if ContextTruncation.showsNotice(truncation, after: boundary) {
                let question = previous.flatMap { $0.role == .user ? $0 : nil }
                notices[(question ?? message).id] = truncation
            }
            boundary = max(boundary, ContextTruncation.boundary(truncation))
        }
        return notices
    }
}
