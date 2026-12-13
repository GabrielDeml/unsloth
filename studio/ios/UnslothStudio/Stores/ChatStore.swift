// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation
import UIKit

/// Thinking controls the active model offers.
struct ReasoningControls: Equatable {
    /// Whether a Think switch is offered; some models always think.
    var showsToggle: Bool
    var alwaysOn: Bool
    var levels: [String]
    var defaultLevel: String?
}

/// Chat state: the thread list, the open conversation, the server's model
/// runtime, and the streaming generation loop.
@MainActor
@Observable
final class ChatStore {
    // MARK: Observable state

    var threads: [ChatThread] = []
    private(set) var isLoadingThreads = false

    /// `nil` means a fresh chat that has not been saved yet.
    private(set) var currentThreadID: String?
    private(set) var messages: [ChatMessage] = []
    private(set) var isLoadingMessages = false
    /// The open chat's history could not be fetched. Sending is held until a
    /// retry works, so a new message cannot be saved over the missing history.
    private(set) var messagesLoadFailed = false

    private(set) var status: InferenceStatus?
    private(set) var models: [LocalModel] = []
    private(set) var loadProgress: ModelLoadProgress?

    /// Connections saved on the server (cloud providers, other servers).
    private(set) var connections: [ProviderConnection] = []
    /// A cloud model chosen in place of the model loaded on the server.
    private(set) var cloudModel: CloudModel?

    private(set) var isGenerating = false
    /// Bumped on every streamed flush so the transcript can follow the tail.
    private(set) var streamTick = 0
    /// Tool calls the user has already allowed or denied.
    private(set) var decidedApprovals = Set<String>()

    /// A user-facing error for the banner; cleared by the view.
    var banner: String?

    /// Which Return chord sends from a hardware keyboard (the account's web preference).
    var sendShortcut = SendShortcut.enter

    let settings = ChatSettings()

    // MARK: Private

    let api: APIClient
    /// Reports errors the app shell must act on (expired session, Access login).
    var onFatalError: ((APIError) -> Void)?

    private var generationTask: Task<Void, Never>?
    /// The generation that owns `isGenerating`. A reply the user walked away
    /// from (opened another chat, deleted this one) loses it and only saves.
    private var activeGeneration: UUID?
    private var activeCancelID: String?
    private var messageLoadTask: Task<Void, Never>?
    private var loadPollTask: Task<Void, Never>?
    private var pendingTitleThreads = Set<String>()
    private var deletedThreadIDs = Set<String>()
    /// Chats started here that the server has not confirmed creating yet.
    private(set) var unsyncedThreadIDs = Set<String>()
    private var providerTraits: [String: ProviderTraits] = [:]
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    /// Reply tasks still running, including their history writes.
    private(set) var runningGenerations = 0

    // Thread list: pins kept on the server, the account's auto-title choice,
    // composer drafts kept on this device, and the message search index.
    var pins = PinState()
    var autoTitle = false
    let drafts = ChatDrafts()
    let search: ChatSearch

    init(api: APIClient) {
        self.api = api
        search = ChatSearch(api: api)
    }

    var currentThread: ChatThread? {
        guard let currentThreadID else { return nil }
        return threads.first { $0.id == currentThreadID }
    }

    /// Whether there is something to chat with: a cloud model, or a model
    /// loaded on the server.
    var hasModel: Bool { cloudModel != nil || status?.hasModel == true }

    var activeModelTitle: String {
        if let cloudModel { return cloudModel.title }
        guard let status, status.hasModel else { return "Select model" }
        if let match = models.first(where: { status.isServing($0) }) { return match.displayName }
        return status.title
    }

    /// Compact name for the top bar.
    var activeModelShortTitle: String { InferenceStatus.trimSuffix(activeModelTitle) }

    var canSearchWeb: Bool {
        if let cloudModel { return cloudModel.supportsStudioTools }
        return status?.supportsTools ?? false
    }

    var canAttachImages: Bool {
        if let cloudModel { return cloudModel.supportsVision }
        return status?.isVision ?? false
    }

    var reasoningControls: ReasoningControls? {
        if let cloudModel {
            guard let reasoning = cloudModel.reasoning else { return nil }
            return ReasoningControls(
                showsToggle: reasoning.canTurnOff,
                alwaysOn: !reasoning.canTurnOff,
                levels: reasoning.levels,
                defaultLevel: reasoning.defaultEffort
            )
        }
        guard let status, status.supportsReasoning else { return nil }
        let effortOnly = status.reasoningStyle == "reasoning_effort"
        return ReasoningControls(
            showsToggle: !status.reasoningAlwaysOn && !effortOnly,
            alwaysOn: status.reasoningAlwaysOn || effortOnly,
            levels: status.reasoningEffortLevels,
            defaultLevel: status.reasoningEffortDefault
        )
    }

    // MARK: Lifecycle

    /// Loads everything the chat screen needs. Throws only errors that mean the
    /// session itself is unusable, so the caller can route to login.
    func start() async throws {
        let statusJSON = try await api.send("GET", "/api/inference/status")
        status = InferenceStatus(json: statusJSON)
        cloudModel = CloudModel.restore()
        async let threads: Void = refreshThreads()
        async let models = refreshModels()
        async let connections: Void = refreshConnections()
        async let chatSettings: Void = refreshChatSettings()
        _ = await (threads, models, connections, chatSettings)
    }

    func reset() {
        generationTask?.cancel()
        messageLoadTask?.cancel()
        loadPollTask?.cancel()
        activeGeneration = nil
        activeCancelID = nil
        threads = []
        messages = []
        currentThreadID = nil
        isLoadingMessages = false
        messagesLoadFailed = false
        status = nil
        models = []
        connections = []
        providerTraits = [:]
        cloudModel = nil
        CloudModel.persist(nil)
        loadProgress = nil
        isGenerating = false
        decidedApprovals = []
        pendingTitleThreads = []
        deletedThreadIDs = []
        unsyncedThreadIDs = []
        resetPins()
        autoTitle = false
        drafts.clear()
        search.reset()
        banner = nil
    }

    /// Cheap refresh when the app returns to the foreground, or after the web
    /// app was used inside it.
    func refreshOnForeground() async {
        guard !isGenerating else { return }
        await refreshStatus()
        await refreshThreads()
        await refreshConnections()
        await refreshChatSettings()
        if let currentThreadID, !isLoadingMessages, !isGenerating {
            await reloadMessages(for: currentThreadID, showSpinner: false)
        }
    }

    // MARK: Threads

    func refreshThreads() async {
        isLoadingThreads = threads.isEmpty
        defer { isLoadingThreads = false }
        // Pins are not part of the thread list, so they are read alongside it.
        async let pins: Void = loadPins()
        do {
            let json = try await api.send(
                "GET", "/api/chat/threads",
                query: [URLQueryItem(name: "include_archived", value: "false")]
            )
            let listed = json["threads"].array
                .compactMap(ChatThread.init(json:))
                .filter { !$0.archived && !deletedThreadIDs.contains($0.id) }
            // A chat whose creation is still on its way to the server is not
            // in the list yet; dropping it would orphan the open conversation.
            unsyncedThreadIDs.subtract(listed.map(\.id))
            let localOnly = threads.filter { unsyncedThreadIDs.contains($0.id) }
            threads = (localOnly + listed).sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            report(error)
        }
        await pins
    }

    func newChat() {
        guard !isGenerating else { return }
        clearOpenChat()
    }

    private func clearOpenChat() {
        messageLoadTask?.cancel()
        currentThreadID = nil
        messages = []
        isLoadingMessages = false
        messagesLoadFailed = false
    }

    func open(_ thread: ChatThread) {
        guard thread.id != currentThreadID else {
            // Tapping the open chat again retries a history load that failed.
            retryLoadingMessages()
            return
        }
        // A reply still streaming in the chat being left is stopped; what has
        // arrived is saved by its own task.
        abandonGeneration()
        messageLoadTask?.cancel()
        currentThreadID = thread.id
        messages = []
        messagesLoadFailed = false
        messageLoadTask = Task { await reloadMessages(for: thread.id, showSpinner: true) }
    }

    /// Fetches the open chat's history again after a failed load.
    func retryLoadingMessages() {
        guard let currentThreadID, messagesLoadFailed, !isLoadingMessages else { return }
        messageLoadTask?.cancel()
        messageLoadTask = Task { await reloadMessages(for: currentThreadID, showSpinner: true) }
    }

    func reloadMessages(for threadID: String, showSpinner: Bool) async {
        if showSpinner { isLoadingMessages = true }
        defer { if currentThreadID == threadID { isLoadingMessages = false } }
        do {
            let json = try await api.send(
                "GET", "/api/chat/threads/\(Self.pathComponent(threadID))/messages"
            )
            let all = json["messages"].array.compactMap(ChatMessage.init(json:))
            guard currentThreadID == threadID, !isGenerating, !Task.isCancelled else { return }
            let branch = MessageTree.activeBranch(all)
            if branch != messages { messages = branch }
            messagesLoadFailed = false
        } catch {
            guard currentThreadID == threadID, !Task.isCancelled else { return }
            // A background refresh leaves what is on screen alone.
            if showSpinner { messagesLoadFailed = true }
            report(error)
        }
    }

    func rename(_ thread: ChatThread, to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = threads.firstIndex(where: { $0.id == thread.id }) else { return }
        let previous = threads[index].title
        threads[index].title = trimmed
        pendingTitleThreads.remove(thread.id)
        do {
            try await api.send(
                "PATCH", "/api/chat/threads/\(Self.pathComponent(thread.id))",
                body: ["title": trimmed]
            )
        } catch {
            if let index = threads.firstIndex(where: { $0.id == thread.id }) {
                threads[index].title = previous
            }
            report(error)
        }
    }

    /// Hides a chat from the list; Settings › Archived chats restores it.
    func archive(_ thread: ChatThread) async {
        if thread.id == currentThreadID {
            abandonGeneration()
            clearOpenChat()
        }
        let snapshot = threads
        threads.removeAll { $0.id == thread.id }
        unsyncedThreadIDs.remove(thread.id)
        do {
            try await api.send(
                "PATCH", "/api/chat/threads/\(Self.pathComponent(thread.id))",
                body: ["archived": true]
            )
        } catch {
            threads = snapshot
            report(error)
        }
    }

    /// Chats hidden with Archive, newest first.
    func archivedThreads() async -> [ChatThread] {
        do {
            let json = try await api.send(
                "GET", "/api/chat/threads",
                query: [URLQueryItem(name: "include_archived", value: "true")]
            )
            return json["threads"].array
                .compactMap(ChatThread.init(json:))
                .filter(\.archived)
                .sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            report(error)
            return []
        }
    }

    /// Puts an archived chat back in the list.
    func unarchive(_ thread: ChatThread) async -> Bool {
        do {
            try await api.send(
                "PATCH", "/api/chat/threads/\(Self.pathComponent(thread.id))",
                body: ["archived": false]
            )
            await refreshThreads()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Returns whether the chat was deleted on the server.
    @discardableResult
    func delete(_ thread: ChatThread) async -> Bool {
        // Marked first, so a reply still streaming into this chat is dropped
        // rather than saved into a thread that is about to be gone.
        deletedThreadIDs.insert(thread.id)
        unsyncedThreadIDs.remove(thread.id)
        if thread.id == currentThreadID {
            abandonGeneration()
            clearOpenChat()
        }
        let snapshot = threads
        threads.removeAll { $0.id == thread.id }
        do {
            try await api.send(
                "DELETE", "/api/chat/threads",
                body: ["ids": [thread.id], "delete_files": false]
            )
            drafts.remove(for: thread.id)
            return true
        } catch {
            deletedThreadIDs.remove(thread.id)
            threads = snapshot
            report(error)
            return false
        }
    }

    // MARK: Models

    func refreshStatus() async {
        do {
            status = InferenceStatus(json: try await api.send("GET", "/api/inference/status"))
        } catch {
            report(error)
        }
    }

    /// Returns an error message when the list could not be fetched.
    @discardableResult
    func refreshModels() async -> String? {
        do {
            let json = try await api.send("GET", "/api/hub/local", timeout: 90)
            var seen = Set<String>()
            models = json["models"].array
                .compactMap(LocalModel.init(json:))
                .filter { seen.insert($0.loadID).inserted }
                .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            return nil
        } catch {
            return report(error)
        }
    }

    /// Downloaded quantizations of a GGUF repo, smallest first.
    func downloadedVariants(of model: LocalModel) async -> [GGUFVariant] {
        do {
            let json = try await api.send(
                "GET", "/api/hub/gguf-variants",
                query: [URLQueryItem(name: "repo_id", value: model.loadID)],
                timeout: 90
            )
            return json["variants"].array.compactMap { item -> GGUFVariant? in
                guard item["downloaded"].bool == true, let quant = item["quant"].string else { return nil }
                return GGUFVariant(quant: quant, sizeBytes: Int64(item["size_bytes"].double ?? 0))
            }.sorted { $0.sizeBytes < $1.sizeBytes }
        } catch {
            report(error)
            return []
        }
    }

    /// Returns an error message when the model did not load.
    @discardableResult
    func load(_ model: LocalModel, variant: String? = nil) async -> String? {
        guard loadProgress == nil else { return nil }
        stop()
        loadProgress = ModelLoadProgress(loadID: model.loadID, displayName: model.displayName)
        startLoadPolling()
        defer {
            loadPollTask?.cancel()
            loadProgress = nil
        }

        var failure: String?
        var body: [String: Any] = ["model_path": model.loadID]
        if let variant { body["gguf_variant"] = variant }
        do {
            // Loads can take minutes for large models on a cold disk.
            let json = try await api.send("POST", "/api/inference/load", body: body, timeout: 1800)
            // The server pads long loads and reports late failures inside a 200.
            let deferred = json["_deferred_error"]
            if !deferred.isNull {
                let detail = deferred["detail"].string ?? "The model failed to load."
                throw APIError.server(status: deferred["status_code"].int ?? 500, message: detail)
            }
            // A model loaded on the server replaces a cloud selection.
            selectCloudModel(nil)
            Haptics.success()
        } catch {
            Haptics.warning()
            failure = report(error)
        }
        await refreshStatus()
        return failure
    }

    /// Returns an error message when the model could not be unloaded.
    @discardableResult
    func unloadActiveModel() async -> String? {
        guard let status, let path = status.modelIdentifier ?? status.activeModel else { return nil }
        if cloudModel == nil { stop() }
        var failure: String?
        do {
            try await api.send("POST", "/api/inference/unload", body: ["model_path": path], timeout: 120)
        } catch {
            failure = report(error)
        }
        await refreshStatus()
        return failure
    }

    private func startLoadPolling() {
        loadPollTask?.cancel()
        loadPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, !Task.isCancelled else { return }
                guard let json = try? await self.api.send(
                    "GET", "/api/inference/load-progress", timeout: 15
                ) else { continue }
                guard !Task.isCancelled, var progress = self.loadProgress else { return }
                progress.phase = json["phase"].string
                if let fraction = json["fraction"].double, (json["bytes_total"].double ?? 0) > 0 {
                    progress.fraction = min(max(fraction, 0), 1)
                }
                self.loadProgress = progress
            }
        }
    }

    // MARK: Cloud models

    /// Lists the connections saved on the server. Quiet on failure: a server
    /// without connections support simply offers none.
    func refreshConnections() async {
        async let listed = try? api.send("GET", "/api/providers/")
        async let registry = try? api.send(
            "GET", "/api/providers/registry",
            query: [URLQueryItem(name: "include_hidden", value: "true")]
        )
        let (list, types) = await (listed, registry)

        if let types {
            var traits: [String: ProviderTraits] = [:]
            for entry in types.array {
                if let type = entry["provider_type"].string { traits[type] = ProviderTraits(json: entry) }
            }
            if !traits.isEmpty { providerTraits = traits }
        }
        guard let list else { return }
        connections = list.array
            .compactMap(ProviderConnection.init(json:))
            .filter { $0.isEnabled && !$0.models.isEmpty }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // A selection whose connection or model was removed on the server is dropped.
        if let chosen = cloudModel,
           !connections.contains(where: { $0.id == chosen.providerID && $0.models.contains(chosen.modelID) }) {
            selectCloudModel(nil)
        }
    }

    func isSelected(_ modelID: String, in connection: ProviderConnection) -> Bool {
        cloudModel?.providerID == connection.id && cloudModel?.modelID == modelID
    }

    /// Chats with a cloud model from now on. The model loaded on the server
    /// stays loaded; it is simply not the one answering.
    func select(_ modelID: String, in connection: ProviderConnection) {
        let traits = providerTraits[connection.providerType] ?? ProviderTraits()
        let model = CloudModel(
            providerID: connection.id,
            providerType: connection.providerType,
            providerName: connection.name,
            modelID: modelID,
            supportsVision: traits.supportsVision,
            supportsStudioTools: traits.supportsStudioTools
        )
        stop()
        selectCloudModel(model)
        Haptics.success()
        Task { await loadReasoningOptions(for: model) }
    }

    /// Goes back to the model loaded on the server.
    func useServerModel() {
        guard cloudModel != nil else { return }
        stop()
        selectCloudModel(nil)
    }

    private func selectCloudModel(_ model: CloudModel?) {
        cloudModel = model
        CloudModel.persist(model)
    }

    /// Asks the provider which reasoning levels the model takes. Best effort:
    /// without an answer the model runs with the provider's default.
    private func loadReasoningOptions(for model: CloudModel) async {
        guard let json = try? await api.send(
            "POST", "/api/providers/model-capabilities",
            body: ["provider_id": model.providerID, "provider_type": model.providerType],
            timeout: 30
        ) else { return }
        guard let entry = json.array.first(where: { $0["id"].string == model.modelID }),
              cloudModel?.id == model.id else { return }
        var updated = model
        updated.reasoning = CloudReasoning(json: entry["reasoning"])
        let modalities = entry["input_modalities"].stringArray
        if !modalities.isEmpty { updated.supportsVision = modalities.contains("image") }
        selectCloudModel(updated)
    }

    // MARK: Sending

    var canSend: Bool {
        !isGenerating && loadProgress == nil && !isLoadingMessages && !messagesLoadFailed
    }

    /// Returns whether the message was accepted, so the composer keeps the
    /// draft when it was not.
    @discardableResult
    func send(text: String, images: [PendingImage] = [], documents: [MessageAttachment] = []) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !(trimmed.isEmpty && images.isEmpty && documents.isEmpty) else { return false }
        guard hasModel else {
            banner = "Choose a model first — tap the model name at the top."
            return false
        }
        drafts.remove(for: currentThreadID)

        // The open chat can vanish from the list (deleted or archived on
        // another device). What follows is then a new chat, not a
        // continuation of that one.
        let existing = currentThread
        if existing == nil, currentThreadID != nil { clearOpenChat() }
        dropUnsavedReplies()

        let thread: ChatThread
        if let existing {
            thread = existing
        } else {
            var created = ChatThread(modelID: cloudModel?.id ?? status?.activeModel ?? "")
            created.title = Self.provisionalTitle(from: trimmed)
            threads.insert(created, at: 0)
            currentThreadID = created.id
            pendingTitleThreads.insert(created.id)
            unsyncedThreadIDs.insert(created.id)
            thread = created
        }

        var user = ChatMessage(
            threadID: thread.id,
            parentID: messages.last?.id,
            role: .user,
            parts: trimmed.isEmpty ? [] : [.text(trimmed)],
            createdAt: Self.stamp(after: messages.last)
        )
        user.attachments = images.map {
            MessageAttachment(id: $0.id, name: $0.name, contentType: "image/jpeg", dataURL: $0.dataURL)
        } + documents
        messages.append(user)

        startGeneration(thread: thread, unsavedUserMessage: user)
        return true
    }

    /// Replaces the last assistant reply with a fresh one. The old reply stays
    /// on the server as a sibling branch, as it does in the web UI.
    func regenerate() {
        guard canSend, hasModel, let thread = currentThread,
              let last = messages.last, last.role == .assistant else { return }
        messages.removeLast()
        guard messages.last?.role == .user else {
            messages.append(last)
            return
        }
        startGeneration(thread: thread, unsavedUserMessage: nil)
    }

    /// Replaces a sent message with an edited copy and answers it again. The
    /// original turn and its replies stay on the server as another branch.
    /// Returns whether the edit was accepted.
    @discardableResult
    func resend(editing original: ChatMessage, text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, hasModel, !trimmed.isEmpty, let thread = currentThread,
              let index = messages.firstIndex(where: { $0.id == original.id }) else { return false }
        // The message shown before it is its parent, including in chats saved
        // before parent links existed.
        let parentID = index > 0 ? messages[index - 1].id : nil
        let previous = index > 0 ? messages[index - 1] : nil
        messages.removeSubrange(index...)
        var edited = ChatMessage(
            threadID: thread.id,
            parentID: parentID,
            role: .user,
            // Images and files inside the original turn carry over.
            parts: [.text(trimmed)] + original.parts.filter { if case .text = $0 { return false } else { return true } },
            createdAt: Self.stamp(after: previous)
        )
        edited.attachments = original.attachments
        messages.append(edited)
        startGeneration(thread: thread, unsavedUserMessage: edited)
        return true
    }

    func stop() {
        guard isGenerating else { return }
        generationTask?.cancel()
        if let cancelID = activeCancelID {
            Task { [api] in
                _ = try? await api.send(
                    "POST", "/api/inference/cancel", body: ["cancel_id": cancelID], timeout: 10
                )
            }
        }
    }

    /// Stops the running reply and frees the screen at once. The reply's own
    /// task still saves what it received.
    private func abandonGeneration() {
        guard isGenerating else { return }
        stop()
        activeGeneration = nil
        activeCancelID = nil
        isGenerating = false
    }

    /// A reply that failed before producing anything stays on screen to show
    /// its error but was never saved, so it must not become a parent.
    private func dropUnsavedReplies() {
        while let last = messages.last, last.role == .assistant, last.isEmpty {
            messages.removeLast()
        }
    }

    /// A timestamp after `previous`. A question and its reply are created in
    /// the same instant; stored to the millisecond, they must still differ.
    private static func stamp(after previous: ChatMessage?) -> Date {
        let now = Date()
        guard let previous else { return now }
        return max(now, previous.createdAt.addingTimeInterval(0.001))
    }

    /// Allows or denies a tool call that is waiting for approval, such as web
    /// search opening a page the model chose.
    func decide(_ call: ToolCall, allow: Bool) {
        guard let approvalID = call.approvalID, decidedApprovals.insert(approvalID).inserted else { return }
        Task { [api] in
            do {
                try await api.send(
                    "POST", "/api/inference/tool-confirm",
                    body: ["approval_id": approvalID, "decision": allow ? "allow" : "deny"],
                    timeout: 20
                )
            } catch {
                self.decidedApprovals.remove(approvalID)
                self.report(error)
            }
        }
    }

    private func startGeneration(thread: ChatThread, unsavedUserMessage: ChatMessage?) {
        let history = messages
        let firstQuestion = history.first { $0.role == .user }?.text
        var assistant = ChatMessage(
            threadID: thread.id, parentID: history.last?.id, role: .assistant, parts: [],
            createdAt: Self.stamp(after: history.last)
        )
        assistant.isStreaming = true
        messages.append(assistant)
        isGenerating = true
        streamTick += 1

        let generation = UUID()
        activeGeneration = generation
        let cancelID = UUID().uuidString.lowercased()
        activeCancelID = cancelID
        let payload = completionPayload(history: history, cancelID: cancelID, threadID: thread.id)
        let draft = assistant

        generationTask = Task { [weak self] in
            guard let self else { return }
            // Keep a short generation alive if the user switches apps.
            self.beginBackgroundWork()
            defer { self.endBackgroundWork() }

            // History writes are ordered: thread, then the user turn, then the reply.
            // The thread is created again on a later turn if an earlier
            // attempt did not reach the server; the server treats it as an update.
            if self.unsyncedThreadIDs.contains(thread.id) {
                let created = await self.persist {
                    try await self.api.send("POST", "/api/chat/threads", body: thread.creationPayload)
                }
                if created { self.unsyncedThreadIDs.remove(thread.id) }
            }
            if let unsavedUserMessage {
                await self.saveMessage(unsavedUserMessage)
            }

            let (outcome, finished) = await self.runStream(payload: payload, draft: draft)

            if self.activeGeneration == generation {
                self.activeGeneration = nil
                self.activeCancelID = nil
                self.isGenerating = false
                self.streamTick += 1
            }

            // The reply is saved from this task's own copy, so it survives the
            // user having moved to another chat in the meantime.
            if let index = self.messages.firstIndex(where: { $0.id == finished.id }) {
                if finished.isEmpty, outcome.error == nil {
                    self.messages.remove(at: index)
                } else {
                    self.messages[index] = finished
                }
            }
            guard !self.deletedThreadIDs.contains(thread.id) else { return }
            if !finished.isEmpty {
                await self.saveMessage(finished)
            }
            await self.touchThread(thread.id)

            if let error = outcome.error {
                self.report(error)
            } else if !outcome.cancelled, self.pendingTitleThreads.contains(thread.id) {
                await self.generateTitle(for: thread.id, question: firstQuestion, reply: finished.text)
            }
        }
    }

    // MARK: Background time

    private func beginBackgroundWork() {
        runningGenerations += 1
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "chat-generation") { [weak self] in
            // Called on the main thread when background time runs out. The
            // task must be ended here, or iOS kills the app instead of
            // suspending it; stopping the reply lets what arrived be saved.
            MainActor.assumeIsolated {
                self?.stop()
                self?.releaseBackgroundTask()
            }
        }
    }

    private func endBackgroundWork() {
        runningGenerations = max(0, runningGenerations - 1)
        if runningGenerations == 0 { releaseBackgroundTask() }
    }

    private func releaseBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Streaming

    private struct StreamOutcome {
        var cancelled = false
        var error: Error?
    }

    /// Streams one reply. Mirrors progress into `messages` while the reply is
    /// still on screen, and returns the finished message either way.
    private func runStream(payload: [String: Any], draft: ChatMessage) async -> (StreamOutcome, ChatMessage) {
        var outcome = StreamOutcome()
        var accumulator = StreamAccumulator()
        var lastFlush = Date.distantPast
        let started = Date()
        let assistantID = draft.id

        func flush(force: Bool = false) {
            let now = Date()
            guard force || now.timeIntervalSince(lastFlush) > 0.05 else { return }
            lastFlush = now
            guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
            let parts = accumulator.parts()
            if messages[index].parts != parts || messages[index].activity != accumulator.activity {
                messages[index].parts = parts
                messages[index].activity = accumulator.activity
                streamTick += 1
            }
        }

        // Tool progress arrives as Unsloth control frames, sent only on request.
        let usesTools = payload["enable_tools"] as? Bool == true
        let headers = usesTools ? ["X-Unsloth-Events": "1"] : [:]

        do {
            for try await event in api.events("/v1/chat/completions", body: payload, headers: headers) {
                if event.data == "[DONE]" { break }
                guard let data = event.data.data(using: .utf8),
                      let chunk = try? JSONValue(data: data) else { continue }

                if !chunk["error"].isNull {
                    let message = chunk["error"]["message"].string ?? "The model stopped with an error."
                    throw APIError.server(status: 500, message: message)
                }
                accumulator.consume(chunk)
                flush()
            }
        } catch is CancellationError {
            outcome.cancelled = true
        } catch {
            outcome.error = error
        }
        if Task.isCancelled { outcome.cancelled = true }
        flush(force: true)

        let timings = accumulator.timings
        var stats = GenerationStats()
        stats.tokensPerSecond = timings["predicted_per_second"].double
        stats.completionTokens = timings["predicted_n"].int ?? accumulator.usage["completion_tokens"].int
        stats.promptTokens = timings["prompt_n"].int ?? accumulator.usage["prompt_tokens"].int
        stats.durationSeconds = Date().timeIntervalSince(started)
        stats.reasoningSeconds = accumulator.reasoningDuration
        stats.finishReason = outcome.cancelled ? "cancelled" : accumulator.finishReason

        var finished = draft
        finished.parts = accumulator.parts(final: true)
        finished.isStreaming = false
        finished.activity = nil
        finished.stats = stats
        finished.serverTimings = timings.isNull ? nil : timings
        if let error = outcome.error {
            finished.errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        return (outcome, finished)
    }

    // MARK: Request building

    private func completionPayload(history: [ChatMessage], cancelID: String, threadID: String) -> [String: Any] {
        var apiMessages: [[String: Any]] = []
        let systemPrompt = settings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !systemPrompt.isEmpty {
            apiMessages.append(["role": "system", "content": systemPrompt])
        }

        for message in history {
            switch message.role {
            case .user:
                // Documents travel as their stored text, which already carries
                // the file's label, joined the way the web app joins them.
                let documents = message.attachments.compactMap { attachment -> String? in
                    guard !attachment.isImage, let text = attachment.text, !text.isEmpty else { return nil }
                    return text
                }
                let text = ([message.text] + documents).filter { !$0.isEmpty }.joined(separator: "\n")
                let images = message.imageSources
                if images.isEmpty {
                    guard !text.isEmpty else { continue }
                    apiMessages.append(["role": "user", "content": text])
                } else {
                    var parts: [[String: Any]] = []
                    if !text.isEmpty { parts.append(["type": "text", "text": text]) }
                    for source in images {
                        parts.append(["type": "image_url", "image_url": ["url": source]])
                    }
                    apiMessages.append(["role": "user", "content": parts])
                }
            case .assistant:
                guard !message.text.isEmpty else { continue }
                apiMessages.append(["role": "assistant", "content": message.text])
            case .system:
                continue
            }
        }

        var payload: [String: Any] = [
            "model": cloudModel?.modelID ?? status?.activeModel ?? "default",
            "messages": apiMessages,
            "stream": true,
            "stream_options": ["include_usage": true],
            "thread_id": threadID,
        ]
        if settings.webSearchEnabled, canSearchWeb {
            payload["enable_tools"] = true
            payload["enabled_tools"] = ["web_search"]
        } else {
            payload["enable_tools"] = false
        }
        // Sampling fields are omitted unless overridden, so the server applies
        // the model's own recommended defaults.
        if let temperature = settings.temperature { payload["temperature"] = temperature }
        if let maxTokens = settings.maxTokens { payload["max_tokens"] = maxTokens }

        if let cloudModel {
            payload.merge(cloudModel.routingFields) { _, new in new }
            if payload["enable_tools"] as? Bool == true {
                // Search runs on the Studio server, not as the provider's own
                // hosted search.
                payload["run_tools_locally"] = true
            }
            if let reasoning = cloudModel.reasoning {
                let enabled = settings.reasoningEnabled || !reasoning.canTurnOff
                if enabled {
                    let chosen = settings.reasoningEffort.flatMap { reasoning.levels.contains($0) ? $0 : nil }
                    let fallback = reasoning.defaultEffort.flatMap { reasoning.levels.contains($0) ? $0 : nil }
                    if let effort = chosen ?? fallback { payload["reasoning_effort"] = effort }
                } else {
                    payload["reasoning_effort"] = "none"
                }
            }
            return payload
        }

        payload["cancel_id"] = cancelID
        if let status, status.supportsReasoning {
            let enabled = settings.reasoningEnabled || status.reasoningAlwaysOn
            let effort = settings.reasoningEffort.flatMap { status.reasoningEffortLevels.contains($0) ? $0 : nil }
            switch status.reasoningStyle {
            case "enable_thinking_effort":
                payload["enable_thinking"] = enabled
                if enabled, let effort { payload["reasoning_effort"] = effort }
            case "reasoning_effort":
                if let effort { payload["reasoning_effort"] = effort }
            default:
                payload["enable_thinking"] = enabled
            }
        }
        return payload
    }

    // MARK: Persistence

    private func saveMessage(_ message: ChatMessage) async {
        await persist {
            try await self.api.send(
                "PUT",
                "/api/chat/threads/\(Self.pathComponent(message.threadID))/messages/\(Self.pathComponent(message.id))",
                body: message.storagePayload
            )
        }
    }

    private func touchThread(_ threadID: String) async {
        let now = Date()
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index].updatedAt = now
            let thread = threads.remove(at: index)
            threads.insert(thread, at: 0)
        }
        await persist {
            try await self.api.send(
                "PATCH", "/api/chat/threads/\(Self.pathComponent(threadID))",
                body: ["updatedAt": now.milliseconds]
            )
        }
    }

    /// History writes are best-effort: a failed save must not lose the reply
    /// the user is looking at, so it surfaces as a banner instead of throwing.
    /// Returns whether the write reached the server.
    @discardableResult
    private func persist(_ operation: @escaping () async throws -> JSONValue) async -> Bool {
        do {
            _ = try await operation()
            return true
        } catch is CancellationError {
            // The user stopped the reply; history writes still matter.
            return (try? await Task.detached { try await operation() }.value) != nil
        } catch {
            report(error, prefix: "Couldn't save to chat history. ")
            return false
        }
    }

    // MARK: Titles

    private func generateTitle(for threadID: String, question: String?, reply: String) async {
        pendingTitleThreads.remove(threadID)
        // Off by default in the web app: the first line of the question is the title.
        guard autoTitle, hasModel, let question, !question.isEmpty, !reply.isEmpty,
              let provisional = threads.first(where: { $0.id == threadID })?.title else { return }

        let excerpt = "User: \(String(question.prefix(600)))\nAssistant: \(String(reply.prefix(600)))"
        var payload: [String: Any] = [
            "model": cloudModel?.modelID ?? status?.activeModel ?? "default",
            "stream": false,
            "temperature": 0.2,
            "max_tokens": 24,
            "enable_tools": false,
            "messages": [
                ["role": "system", "content": Self.titlePrompt],
                ["role": "user", "content": excerpt],
            ],
        ]
        if let cloudModel {
            payload.merge(cloudModel.routingFields) { _, new in new }
            // Reasoning models spend a small budget on thinking alone.
            payload["max_tokens"] = 64
            if cloudModel.reasoning?.canTurnOff == true { payload["reasoning_effort"] = "none" }
        } else {
            payload["top_p"] = 0.9
            payload["top_k"] = 20
            payload["repetition_penalty"] = 1.0
            payload["enable_thinking"] = false
            payload["reasoning_effort"] = "none"
        }
        guard let raw = await titleText(payload: payload, streamed: cloudModel != nil),
              let title = Self.normalizeTitle(raw),
              let index = threads.firstIndex(where: { $0.id == threadID }),
              // A rename made while the title was being written wins.
              threads[index].title == provisional else { return }

        threads[index].title = title
        _ = try? await api.send(
            "PATCH", "/api/chat/threads/\(Self.pathComponent(threadID))",
            body: ["title": title, "expectedTitle": provisional]
        )
    }

    /// Runs the title request. Connections answer as an event stream even
    /// when asked not to stream, so cloud titles are read as one.
    func titleText(payload: [String: Any], streamed: Bool) async -> String? {
        guard streamed else {
            let json = try? await api.send("POST", "/v1/chat/completions", body: payload, timeout: 60)
            return json?["choices"][0]["message"]["content"].string
        }
        var request = payload
        request["stream"] = true
        var accumulator = StreamAccumulator()
        do {
            for try await event in api.events("/v1/chat/completions", body: request) {
                if event.data == "[DONE]" { break }
                guard let data = event.data.data(using: .utf8),
                      let chunk = try? JSONValue(data: data) else { continue }
                if !chunk["error"].isNull { return nil }
                accumulator.consume(chunk)
            }
        } catch {
            return nil
        }
        let text = accumulator.parts(final: true).compactMap { part -> String? in
            if case .text(let value) = part { return value }
            return nil
        }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    private static let titlePrompt =
        "Write 1 concise chat title summarizing the conversation topic, not the user's exact wording. "
        + "Use the assistant reply as context when provided. Rules: 2-6 words, no quotes, no punctuation, "
        + "do not echo input. Write the title in the same language as the conversation. Output title only."

    /// The web app's title for a chat that is not titled by a model: the
    /// first line of the question, whitespace collapsed, at most 120 UTF-16
    /// units including the ellipsis.
    static func provisionalTitle(from text: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let cleaned = firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !cleaned.isEmpty else { return ChatThread.untitled }
        let limit = 120
        guard cleaned.utf16.count > limit else { return cleaned }
        var clipped = ""
        for character in cleaned {
            if clipped.utf16.count + character.utf16.count > limit - 1 { break }
            clipped.append(character)
        }
        while clipped.last?.isWhitespace == true { clipped.removeLast() }
        return clipped + "…"
    }

    static func normalizeTitle(_ raw: String) -> String? {
        var text = StreamAccumulator.split(content: raw).answer
        text = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        text = text.replacingOccurrences(of: "Title:", with: "", options: [.caseInsensitive, .anchored])
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”‘’`*#.:;-—"))
        let words = text.split(separator: " ").prefix(6).joined(separator: " ")
        let title = String(words.prefix(60)).trimmingCharacters(in: .whitespaces)
        return title.count >= 2 ? title : nil
    }

    // MARK: Errors

    /// Shows the error in the banner, or hands it to the app shell when it
    /// means the session is unusable. Returns the message that was shown.
    @discardableResult
    func report(_ error: Error, prefix: String = "") -> String? {
        if error is CancellationError { return nil }
        if let apiError = error as? APIError {
            switch apiError {
            case .cloudflareAccessRequired, .sessionExpired, .passwordChangeRequired:
                onFatalError?(apiError)
                return nil
            default:
                break
            }
        }
        let description = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        banner = prefix + description
        return prefix + description
    }

    static func pathComponent(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - Stream accumulation

/// Folds OpenAI-style streaming chunks (plus Unsloth tool frames) into
/// reasoning, answer text and tool calls, in the order they happened.
struct StreamAccumulator {
    private enum Segment {
        case content(String)
        case tool(ToolCall)
    }

    private var segments: [Segment] = []
    private(set) var reasoning = ""
    private(set) var finishReason: String?
    private(set) var usage: JSONValue = .null
    private(set) var timings: JSONValue = .null
    /// Latest server status line, cleared once text flows again.
    private(set) var activity: String?

    private var reasoningStarted: Date?
    private var reasoningEnded: Date?

    mutating func consume(_ chunk: JSONValue) {
        if let type = chunk["type"].string, chunk["choices"].isNull {
            consumeControlFrame(type, chunk)
            return
        }
        if !chunk["usage"].isNull { usage = chunk["usage"] }
        if !chunk["timings"].isNull { timings = chunk["timings"] }

        for choice in chunk["choices"].array {
            let delta = choice["delta"]
            if let piece = delta["reasoning_content"].string ?? delta["reasoning"].string, !piece.isEmpty {
                if reasoningStarted == nil { reasoningStarted = Date() }
                reasoning += piece
            }
            if let piece = delta["content"].string, !piece.isEmpty {
                if case .content(let existing)? = segments.last {
                    segments[segments.count - 1] = .content(existing + piece)
                } else {
                    segments.append(.content(piece))
                }
                activity = nil
            }
            if let reason = choice["finish_reason"].string { finishReason = reason }
        }

        // Models that inline their thinking as <think>…</think> in `content`.
        var sawInlineThinking = false
        var sawAnswer = false
        for case .content(let text) in segments {
            let split = Self.split(content: text)
            if !split.reasoning.isEmpty { sawInlineThinking = true }
            if !split.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sawAnswer = true }
        }
        if sawInlineThinking, reasoningStarted == nil { reasoningStarted = Date() }
        if sawAnswer, reasoningStarted != nil, reasoningEnded == nil { reasoningEnded = Date() }
    }

    private mutating func consumeControlFrame(_ type: String, _ frame: JSONValue) {
        switch type {
        case "tool_status":
            let text = frame["content"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            activity = text.isEmpty ? nil : text
        case "tool_start":
            let id = frame["tool_call_id"].string ?? UUID().uuidString
            // Time spent in tools is not thinking time.
            if reasoningStarted != nil, reasoningEnded == nil { reasoningEnded = Date() }
            let approvalID = frame["awaiting_confirmation"].bool == true ? frame["approval_id"].string : nil
            if let index = segments.firstIndex(where: {
                if case .tool(let call) = $0 { return call.id == id } else { return false }
            }) {
                // A repeated start for the same call only updates its approval state.
                if case .tool(var call) = segments[index] {
                    call.approvalID = approvalID
                    segments[index] = .tool(call)
                }
                return
            }
            segments.append(.tool(ToolCall(
                id: id,
                name: frame["tool_name"].string ?? "tool",
                arguments: frame["arguments_text"].string ?? "",
                result: nil,
                approvalID: approvalID
            )))
            if approvalID != nil { activity = nil }
        case "tool_end":
            let id = frame["tool_call_id"].string
            for index in segments.indices.reversed() {
                guard case .tool(var call) = segments[index], call.id == id || id == nil else { continue }
                call.result = frame["result"].string ?? ""
                call.approvalID = nil
                segments[index] = .tool(call)
                break
            }
            activity = nil
        default:
            break
        }
    }

    var reasoningDuration: Double? {
        guard let reasoningStarted else { return nil }
        return (reasoningEnded ?? Date()).timeIntervalSince(reasoningStarted)
    }

    /// `final` drops approval prompts: once the stream has ended nothing is
    /// waiting for an answer any more.
    func parts(final: Bool = false) -> [MessagePart] {
        var thinking = [reasoning.trimmingCharacters(in: .whitespacesAndNewlines)]
        var body: [MessagePart] = []
        for segment in segments {
            switch segment {
            case .content(let text):
                let split = Self.split(content: text)
                thinking.append(split.reasoning.trimmingCharacters(in: .whitespacesAndNewlines))
                if !split.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    body.append(.text(split.answer.trimmingCharacters(in: .newlines)))
                }
            case .tool(var call):
                if final { call.approvalID = nil }
                body.append(.toolCall(call))
            }
        }
        let joined = thinking.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return (joined.isEmpty ? [] : [.reasoning(joined)]) + body
    }

    /// Splits a leading `<think>` block out of `content`. Tolerates a partial
    /// opening tag and a missing closing tag, both normal mid-stream.
    static func split(content: String) -> (reasoning: String, answer: String) {
        let open = "<think>"
        let close = "</think>"
        let trimmed = content.drop(while: { $0.isWhitespace })
        if trimmed.isEmpty { return ("", "") }
        if open.hasPrefix(trimmed) { return ("", "") } // "<thi" so far
        guard trimmed.hasPrefix(open) else {
            // Some templates emit only the closing tag after silent thinking.
            if let range = content.range(of: close), !content[..<range.lowerBound].contains("<") {
                return (String(content[..<range.lowerBound]), String(content[range.upperBound...]))
            }
            return ("", content)
        }
        let body = trimmed.dropFirst(open.count)
        if let range = body.range(of: close) {
            return (String(body[..<range.lowerBound]), String(body[range.upperBound...]))
        }
        // Hide a partially streamed "</thi".
        var thinking = String(body)
        for length in stride(from: close.count - 1, to: 0, by: -1) where thinking.hasSuffix(close.prefix(length)) {
            thinking.removeLast(length)
            break
        }
        return (thinking, "")
    }
}

// MARK: - Per-device chat settings

@MainActor
@Observable
final class ChatSettings {
    private enum Keys {
        static let systemPrompt = "chat.systemPrompt"
        static let temperature = "chat.temperature"
        static let maxTokens = "chat.maxTokens"
        static let reasoningEnabled = "chat.reasoningEnabled"
        static let reasoningEffort = "chat.reasoningEffort"
        static let webSearchEnabled = "chat.webSearchEnabled"
        static let appearance = "app.appearance"
    }

    private let defaults = UserDefaults.standard

    var systemPrompt: String { didSet { defaults.set(systemPrompt, forKey: Keys.systemPrompt) } }
    /// `nil` uses the loaded model's recommended value.
    var temperature: Double? { didSet { defaults.set(temperature, forKey: Keys.temperature) } }
    var maxTokens: Int? { didSet { defaults.set(maxTokens, forKey: Keys.maxTokens) } }
    var reasoningEnabled: Bool { didSet { defaults.set(reasoningEnabled, forKey: Keys.reasoningEnabled) } }
    var reasoningEffort: String? { didSet { defaults.set(reasoningEffort, forKey: Keys.reasoningEffort) } }
    var webSearchEnabled: Bool { didSet { defaults.set(webSearchEnabled, forKey: Keys.webSearchEnabled) } }
    var appearance: Appearance {
        didSet {
            defaults.set(appearance.rawValue, forKey: Keys.appearance)
            appearance.apply()
        }
    }

    init() {
        systemPrompt = defaults.string(forKey: Keys.systemPrompt) ?? ""
        temperature = defaults.object(forKey: Keys.temperature) as? Double
        maxTokens = defaults.object(forKey: Keys.maxTokens) as? Int
        reasoningEnabled = defaults.object(forKey: Keys.reasoningEnabled) as? Bool ?? true
        reasoningEffort = defaults.string(forKey: Keys.reasoningEffort)
        webSearchEnabled = defaults.bool(forKey: Keys.webSearchEnabled)
        appearance = defaults.string(forKey: Keys.appearance).flatMap(Appearance.init(rawValue:)) ?? .system
    }
}
