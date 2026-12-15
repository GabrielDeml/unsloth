// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

// A chat runs with its own settings when it has them (system prompt,
// sampling, thinking), as in the web app. What a chat does not set comes from
// this device's settings, then from the defaults saved with the account, then
// from the model.

/// Writes to chats' settings that the server has not confirmed yet, and
/// what the server puts ahead of every chat's system prompt.
@MainActor
final class ChatSettingsWrites {
    /// Changes not confirmed by the server yet, by chat, so a list refresh
    /// that lands first does not show the old values.
    var unsaved: [String: [String: JSONValue]] = [:]
    /// Changes waiting out a short pause, so dragging a slider or typing a
    /// prompt sends one write instead of one per step, and changes a failed
    /// write gave back for the next one.
    var pending: [String: [String: JSONValue]] = [:]
    var timers: [String: Task<Void, Never>] = [:]
    /// Chats with a write on its way; a chat has one at a time, so the
    /// server sees them in order.
    var sending = Set<String>()
    /// Orders this device's writes: the server refuses a write older than
    /// the last one it applied from the same writer.
    let writer = UUID().uuidString.lowercased()
    var sequence = 0
    /// The instant a chat's system prompt date variables were filled in with.
    var promptClocks: [String: Date] = [:]
    /// What the server puts ahead of every chat's system prompt.
    var instructions = ChatInstructions()
    /// Reads of that, by what they read, so sends close together share one.
    var contextReads: [String: ContextRead] = [:]

    struct ContextRead {
        let id: UUID
        let task: Task<Void, Never>
        /// When the read ended; `nil` while it is out.
        var finished: Date?
    }

    func reset() {
        timers.values.forEach { $0.cancel() }
        timers = [:]
        pending = [:]
        sending = []
        unsaved = [:]
        promptClocks = [:]
        instructions = ChatInstructions()
        contextReads = [:]
    }
}

extension ChatStore {
    // MARK: Resolving

    /// What a reply in `thread` is sent with; `nil` for a chat not started yet.
    /// The account's values are the ones the web app keeps for the model in use.
    func resolvedSettings(for thread: ChatThread?) -> ResolvedChatSettings {
        let own = thread?.settings
        let device = settings
        let account = modelRecord.map { accountChatDefaults.forModel($0.id, variant: $0.variant) } ?? accountChatDefaults
        var resolved = ResolvedChatSettings()

        if let prompt = own?.systemPrompt {
            resolved.systemPrompt = prompt
            resolved.systemVariables = own?.systemVariables ?? ""
        } else if !device.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolved.systemPrompt = device.systemPrompt
        } else if let prompt = account.systemPrompt {
            resolved.systemPrompt = prompt
            resolved.systemVariables = account.systemVariables ?? ""
        }

        for key in SamplingKey.allCases {
            switch own?.sampling(key) ?? .inherit {
            case .value(let value):
                resolved.sampling[key] = value
            case .useDefault:
                break
            case .inherit:
                if let value = device.sampling(key) ?? account.sampling[key] { resolved.sampling[key] = value }
            }
        }
        switch own?.seed ?? .inherit {
        case .value(let seed): resolved.seed = seed
        case .useDefault: resolved.seed = nil
        case .inherit: resolved.seed = device.seed ?? account.seed
        }
        resolved.maxTokens = device.maxTokens ?? account.maxTokens
        // The account's value is whatever the web app last ran with, so a
        // small Qwen's own default goes before it, as a load does there.
        resolved.reasoningEnabled = own?.reasoningEnabled ?? device.reasoningEnabled
            ?? (modelStartsWithThinkingOff ? false : account.reasoningEnabled ?? true)
        resolved.reasoningEffort = own?.reasoningEffort ?? device.reasoningEffort ?? account.reasoningEffort
        resolved.fastMode = account.fastMode
        return resolved
    }

    /// The open chat's settings, or a new chat's.
    var openChatSettings: ResolvedChatSettings { resolvedSettings(for: currentThread) }

    // MARK: Request fields

    /// The system message for a reply, with its variables filled in, behind
    /// what the server puts ahead of every chat's prompt.
    func systemMessage(_ resolved: ResolvedChatSettings, threadID: String) -> String {
        var pinned: Date?
        func clock() -> Date {
            if let pinned { return pinned }
            let now = promptClock(for: threadID)
            pinned = now
            return now
        }
        var prompt = resolved.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.contains("{{") {
            prompt = SystemPromptTemplate.resolve(prompt, variables: resolved.systemVariables, at: clock())
        }
        return composedInstructions(chatPrompt: prompt, threadID: threadID, clock: clock)
    }

    /// One instant per chat for up to an hour on the same day, as in the web
    /// app: a prompt that changes every second would defeat the server's
    /// prompt cache.
    private func promptClock(for threadID: String) -> Date {
        let now = Date()
        if let pinned = settingsWrites.promptClocks[threadID] {
            let age = now.timeIntervalSince(pinned)
            if age >= 0, age < 3600, Calendar.current.isDate(pinned, inSameDayAs: now) { return pinned }
        }
        settingsWrites.promptClocks[threadID] = now
        return now
    }

    /// Whether the model in use reads a seed, as in the web app: GGUF, MLX
    /// and the vLLM engine, and a GGUF model on this device. Others would
    /// keep a stale one around.
    var modelTakesSeed: Bool {
        if cloudModel?.runsLlama == true { return true }
        guard cloudModel == nil, let status else { return false }
        return status.isGGUF || status.isMLX || status.engine == "vllm"
    }

    /// Sampling, length and context fields under the web app's names, sent
    /// only when set so the server applies the model's recommended values
    /// otherwise. A cloud model gets only the values its provider takes, as
    /// the web app sends them: providers reject settings they do not take.
    func applyRunSettings(_ resolved: ResolvedChatSettings, to payload: inout [String: Any]) {
        if let maxTokens = resolved.maxTokens { payload["max_tokens"] = maxTokens }
        for key in SamplingKey.allCases where cloudModel?.takesSampling(key) ?? true {
            guard let value = resolved.sampling[key] else { continue }
            // The web app leaves a Top P of 1 out for a cloud model. A model
            // on this device would fall back to Qwen's value instead.
            if let cloudModel, !cloudModel.runsLlama, key == .topP, value >= 1 { continue }
            payload[key.requestField] = key == .topK ? Int(value.rounded()) : value
        }

        let autoCompact = accountChatDefaults.autoCompactEnabled
        if let cloudModel {
            if resolved.fastMode, cloudModel.offersFastMode { payload["fast_mode"] = true }
            // A long chat is shortened by the server instead of failing.
            if let connection = connections.first(where: { $0.id == cloudModel.providerID }) {
                payload.merge(connection.compactionFields(for: cloudModel.modelID, autoCompact: autoCompact)) { _, new in new }
            }
            // A model on this device drops older turns itself.
            if cloudModel.isOnDevice { payload["context_overflow"] = autoCompact ? "truncate_oldest" : "error" }
            if let seed = resolved.seed, modelTakesSeed { payload["seed"] = seed }
            return
        }
        guard let status else { return }
        if let seed = resolved.seed, modelTakesSeed {
            payload["seed"] = seed
        }
        // Older turns are dropped from the model's view rather than the reply
        // failing with a context error, as the web app asks for these engines.
        // With Auto-compact off the error is asked for explicitly, since the
        // server's own fallback may compact.
        if status.isGGUF || status.isMLX || status.isNPU || status.engine != "auto" {
            payload["context_overflow"] = autoCompact ? "truncate_oldest" : "error"
        }
    }

    // MARK: Snapshots

    /// The settings a chat started here stores as its own, as the web app
    /// stores what a new chat starts with. A recommended temperature is left
    /// out unless chosen, so a later model's own recommendation applies.
    func newChatSnapshot() -> ThreadSettings {
        var values = snapshot(of: resolvedSettings(for: nil))
        if tools.newChatRetrieval != .off { values.merge(tools.newChatRetrieval.settingsChanges) }
        return values
    }

    /// The other sampling values and the seed are stored only once changed
    /// for the chat, so until then they follow this device's settings.
    private func snapshot(of resolved: ResolvedChatSettings) -> ThreadSettings {
        var values: [String: JSONValue] = [
            "systemPrompt": .string(resolved.systemPrompt),
            "reasoningEnabled": .bool(resolved.reasoningEnabled),
        ]
        if !resolved.systemVariables.isEmpty { values["systemVariables"] = .string(resolved.systemVariables) }
        if let effort = resolved.reasoningEffort, SamplingKey.storableEfforts.contains(effort) {
            values["reasoningEffort"] = .string(effort)
        }
        if let temperature = resolved.sampling[.temperature], SamplingKey.temperature.bounds.contains(temperature) {
            values["temperature"] = .number(temperature)
            values["temperatureEdited"] = .bool(true)
        }
        return ThreadSettings(values: values)
    }

    // MARK: Editing a chat's settings

    /// Saves changes to a chat's own settings. They show at once and reach
    /// the server after a short pause.
    func updateSettings(_ changes: [String: JSONValue], ofThread threadID: String) {
        guard !changes.isEmpty, let index = threads.firstIndex(where: { $0.id == threadID }) else { return }
        var updated = threads[index].settings ?? ThreadSettings()
        updated.merge(changes)
        threads[index].settings = updated
        settingsWrites.unsaved[threadID, default: [:]].merge(changes) { _, new in new }
        settingsWrites.pending[threadID, default: [:]].merge(changes) { _, new in new }

        settingsWrites.timers[threadID]?.cancel()
        settingsWrites.timers[threadID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await self?.sendSettings(ofThread: threadID)
        }
    }

    /// Sends a chat's pending changes with the web app's patch protocol: the
    /// changed keys, what the chat runs with now as fallbacks for keys it
    /// has never stored, and this device's writer id and sequence so an
    /// older write never lands over a newer one. One write per chat is on
    /// its way at a time: the server answers a write older than one it
    /// applied with success but drops it. Changes made meanwhile follow
    /// once it is done.
    private func sendSettings(ofThread threadID: String) async {
        settingsWrites.timers[threadID] = nil
        let session = self.session
        guard settingsWrites.sending.insert(threadID).inserted else { return }
        defer { if session == self.session { settingsWrites.sending.remove(threadID) } }

        while settingsWrites.timers[threadID] == nil,
              let changes = settingsWrites.pending.removeValue(forKey: threadID), !changes.isEmpty {
            await waitUntilCreated(threadID)
            guard session == self.session, !deletedThreadIDs.contains(threadID),
                  let thread = threads.first(where: { $0.id == threadID }) else { return }

            let fallbacks = snapshot(of: resolvedSettings(for: thread)).values.filter { changes[$0.key] == nil }
            settingsWrites.sequence += 1
            var body: [String: Any] = [
                "settingsPatch": changes.mapValues(\.any),
                "settingsSeq": settingsWrites.sequence,
                "settingsWriter": settingsWrites.writer,
            ]
            if !fallbacks.isEmpty { body["settingsDefaults"] = fallbacks.mapValues(\.any) }
            do {
                try await api.send("PATCH", "/api/chat/threads/\(Self.pathComponent(threadID))", body: body)
            } catch {
                guard session == self.session else { return }
                // Kept for the next write, under any newer edit of the same keys.
                settingsWrites.pending[threadID, default: [:]].merge(changes) { newer, _ in newer }
                report(error, prefix: "Couldn't save this chat's settings. ")
                return
            }
            guard session == self.session else { return }
            if var unsaved = settingsWrites.unsaved[threadID] {
                // What this write carried is settled, unless a newer edit changed it again.
                for (key, value) in changes where unsaved[key] == value { unsaved.removeValue(forKey: key) }
                settingsWrites.unsaved[threadID] = unsaved.isEmpty ? nil : unsaved
            }
        }
    }

    /// The thread list leaves settings out, so a freshly listed chat keeps
    /// the settings already read for it, with edits the server has not
    /// confirmed yet on top.
    func withKnownSettings(_ listed: [ChatThread]) -> [ChatThread] {
        let known = Dictionary(threads.compactMap { thread in thread.settings.map { (thread.id, $0) } }) { first, _ in first }
        guard !known.isEmpty || !settingsWrites.unsaved.isEmpty else { return listed }
        return listed.map { thread in
            var thread = thread
            if thread.settings == nil { thread.settings = known[thread.id] }
            return withUnsavedSettings(thread)
        }
    }

    private func withUnsavedSettings(_ thread: ChatThread) -> ChatThread {
        guard let changes = settingsWrites.unsaved[thread.id] else { return thread }
        var thread = thread
        var settings = thread.settings ?? ThreadSettings()
        settings.merge(changes)
        thread.settings = settings
        return thread
    }

    /// Reads a chat's own settings again, quietly.
    func refreshSettings(ofThread threadID: String) async {
        try? await loadSettings(ofThread: threadID)
    }

    /// Reads a chat's own settings, which only the single-chat read carries,
    /// and, beside them, what its project adds. A reply sent before the
    /// project read lands waits for it (see `refreshReplyContext`).
    func loadSettings(ofThread threadID: String) async throws {
        guard !unsyncedThreadIDs.contains(threadID) else { return }
        if let project = projectID(ofThread: threadID) { projectRead(project) }
        let session = self.session
        let json = try await api.send("GET", "/api/chat/threads/\(Self.pathComponent(threadID))", timeout: 20)
        guard session == self.session else { return }
        guard let stored = ChatThread(json: json) else { throw APIError.invalidResponse }
        guard let index = threads.firstIndex(where: { $0.id == threadID }) else { return }
        var thread = threads[index]
        thread.settings = stored.settings
        thread = withUnsavedSettings(thread)
        if threads[index].settings != thread.settings { threads[index].settings = thread.settings }
        // A knowledge base made since the list was read shows once it is read again.
        if let base = unlistedKnowledgeBase(ofThread: threadID) { knowledgeBaseRead(base) }
        // Changes a failed write left behind go out again now the server answers.
        if settingsWrites.pending[threadID] != nil, settingsWrites.timers[threadID] == nil {
            Task { await sendSettings(ofThread: threadID) }
        }
    }

    /// A chat started a moment ago may still be on its way to the server; a
    /// write to it waits for the creation, for up to ten seconds.
    func waitUntilCreated(_ threadID: String) async {
        for _ in 0..<40 where unsyncedThreadIDs.contains(threadID) {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    // MARK: Controls

    var thinkingEnabled: Bool { openChatSettings.reasoningEnabled }

    /// Thinking on or off for the open chat, or for new chats when none is open.
    func setThinking(_ enabled: Bool) {
        if enabled {
            turnSearchOffForThinking()
        } else if preservesThinking == true {
            // As in the web app: kept thinking means nothing with thinking off.
            Task { await setPreserveThinking(false) }
        }
        if let thread = currentThread {
            guard enabled != thinkingEnabled else { return }
            updateSettings(["reasoningEnabled": .bool(enabled)], ofThread: thread.id)
        } else {
            settings.reasoningEnabled = enabled
        }
    }

    var chosenReasoningEffort: String? { openChatSettings.reasoningEffort }

    func setReasoningEffort(_ level: String) {
        if let thread = currentThread, SamplingKey.storableEfforts.contains(level) {
            guard level != chosenReasoningEffort else { return }
            updateSettings(["reasoningEffort": .string(level)], ofThread: thread.id)
        } else {
            settings.reasoningEffort = level
        }
    }

    func setSystemPrompt(_ prompt: String, ofThread threadID: String) {
        updateSettings(["systemPrompt": .string(prompt)], ofThread: threadID)
    }

    /// `nil` hands the temperature back to the model, as clearing the web
    /// app's "edited" marker does. The web app also stores the model's
    /// recommendation then, and applies a stored value when it reopens the chat.
    func setTemperature(_ value: Double?, ofThread threadID: String) {
        if let value {
            updateSettings(["temperature": .number(value), "temperatureEdited": .bool(true)], ofThread: threadID)
        } else {
            var changes: [String: JSONValue] = ["temperatureEdited": .bool(false)]
            if let recommended = recommendedSampling(.temperature) {
                changes["temperature"] = .number(recommended)
            }
            updateSettings(changes, ofThread: threadID)
        }
    }

    /// A chat's own value for a sampling value beyond temperature, marked as
    /// chosen as the web app marks it. `nil` clears the chat's value, so this
    /// device's setting or the model's default applies.
    func setSampling(_ key: SamplingKey, to value: Double?, ofThread threadID: String) {
        var changes: [String: JSONValue] = [
            key.rawValue: value.map { .number(key == .topK ? $0.rounded() : $0) } ?? .null,
        ]
        if let marker = key.editedMarker { changes[marker] = value == nil ? .null : .bool(true) }
        if key == .minP { changes["minPMode"] = value == nil ? .null : .string("custom") }
        updateSettings(changes, ofThread: threadID)
    }

    /// `nil` draws a fresh seed for each reply, as a cleared seed does in the web app.
    func setSeed(_ seed: Int?, ofThread threadID: String) {
        updateSettings(["seed": seed.map { .number(Double($0)) } ?? .null], ofThread: threadID)
    }
}
