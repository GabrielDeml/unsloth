// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation

// Deep Research runs on the server, as in the web app. With the Tools menu's
// switch on, a reply is offered the deep_research tool; when the model hands
// the question off, the phone starts a research run bound to that reply. The
// server plans, waits for the plan to be approved, searches and writes the
// report into the reply itself, so the run keeps going with the app closed.
// The phone follows a run's events while it knows of it, and reads the chat
// again when it ends.

/// Deep Research as this device uses it: whether new replies are offered it
/// (this device's choice, for chats that keep none of their own, like the
/// other tools), and the runs it knows of.
@MainActor
@Observable
final class ChatResearch {
    private static let armedKey = "chat.deepResearchEnabled"

    var armed: Bool { didSet { UserDefaults.standard.set(armed, forKey: Self.armedKey) } }
    /// False once the server said it has no research runs.
    var supported = true
    /// Known runs, by id.
    var runs: [String: ResearchRun] = [:]
    /// What a running run last reported doing, by run id.
    var activity: [String: String] = [:]
    /// Chats whose Deep Research is used up.
    var spentThreadIDs = Set<String>()
    /// Runs with an approve, stop or retry request on its way.
    var pendingRunIDs = Set<String>()
    /// Plans edited here and not yet approved, by run id.
    var planDrafts: [String: ResearchPlanDraft] = [:]

    /// Event readers, by run id.
    @ObservationIgnored var followers: [String: Task<Void, Never>] = [:]
    /// Replies offered the deep_research tool, by their run id, with the
    /// model they were sent to, as a research run asks for it.
    @ObservationIgnored var handoffs: [String: [String: Any]] = [:]

    init() {
        armed = UserDefaults.standard.bool(forKey: Self.armedKey)
    }
}

/// Plans edited here and not yet approved, by server and account, then by
/// run id, so an edit outlives the app being closed. Cleared on sign-out.
enum SavedResearchPlans {
    private static let defaultsKey = "chat.researchPlanDrafts"

    static func contains(_ runID: String) -> Bool {
        saved.values.contains { $0[runID] != nil }
    }

    static func draft(_ runID: String, in scope: String) -> ResearchPlanDraft? {
        saved[scope]?[runID]
    }

    static func set(_ draft: ResearchPlanDraft?, runID: String, in scope: String) {
        var all = saved
        all[scope, default: [:]][runID] = draft
        if all[scope]?.isEmpty == true { all[scope] = nil }
        if all.isEmpty {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } else if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    private static var saved: [String: [String: ResearchPlanDraft]] {
        let data = UserDefaults.standard.data(forKey: defaultsKey)
        return data.flatMap { try? JSONDecoder().decode([String: [String: ResearchPlanDraft]].self, from: $0) } ?? [:]
    }
}

extension ChatStore {
    // MARK: Availability

    /// Whether replies in this chat can hand off to Deep Research: the model
    /// runs the server's tools, the chat is not a compare chat, and its
    /// research is not used up or running. `nil` is a chat not started yet.
    func canDeepResearch(in threadID: String?) -> Bool {
        guard research.supported, canSearchWeb else { return false }
        guard let threadID else { return true }
        if threads.first(where: { $0.id == threadID })?.pairID != nil { return false }
        return !research.spentThreadIDs.contains(threadID) && activeResearchRun(in: threadID) == nil
    }

    /// The switch in the Tools menu is shown for the open chat.
    var canDeepResearchHere: Bool { canDeepResearch(in: currentThreadID) }

    var researchArmedHere: Bool { isToolOnHere(.deepResearch) && canDeepResearchHere }

    func activeResearchRun(in threadID: String) -> ResearchRun? {
        research.runs.values.first { $0.threadID == threadID && !$0.isTerminal }
    }

    /// The open chat is researching: it takes no new message meanwhile.
    var openChatIsResearching: Bool {
        currentThreadID.map { activeResearchRun(in: $0) != nil } ?? false
    }

    /// Chats with a run this device knows is still going.
    var researchingThreadIDs: Set<String> {
        Set(research.runs.values.filter { !$0.isTerminal }.map(\.threadID))
    }

    /// The run a reply shows. A stopped run that moved on to a later
    /// question belongs to that question's reply only.
    func researchRun(for message: ChatMessage) -> ResearchRun? {
        guard message.role == .assistant, let id = message.researchRunID, let run = research.runs[id] else { return nil }
        guard run.assistantMessageID == nil || run.assistantMessageID == message.id else { return nil }
        return run
    }

    // MARK: Offering the hand-off

    /// Called as a reply is sent: remembers to offer it the deep_research
    /// tool, with the model it goes to.
    func noteResearchHandoff(runID: String, threadID: String) {
        guard isToolOn(.deepResearch, threadID: threadID), canDeepResearch(in: threadID),
              let inference = researchInferenceRequest(threadID: threadID) else { return }
        research.handoffs[runID] = inference
    }

    /// Offers the deep_research tool in a reply's request. It runs in the
    /// server's tool loop, so the loop is asked for even with no other tool.
    func armResearch(_ payload: inout [String: Any], cancelID: String, threadID: String) {
        guard research.handoffs[cancelID] != nil else { return }
        payload["deep_research_armed"] = true
        // Already Studio's tool loop; a request with only the provider's
        // own tools joins it, keeping them.
        guard payload["enable_tools"] as? Bool != true || payload["permission_mode"] == nil else { return }
        let mode = permissionMode(threadID: threadID)
        payload["enable_tools"] = true
        payload["enabled_tools"] = payload["enabled_tools"] as? [String] ?? [String]()
        payload["permission_mode"] = mode.rawValue
        payload["sandbox_level"] = "high"
        payload["bypass_permissions"] = false
        payload["nudge_tool_calls"] = false
        if mode == .ask { payload["confirm_tool_calls"] = true }
    }

    /// After a reply ends: when the model handed the question off, starts
    /// the research run that answers in that reply's place.
    func startHandedOffResearch(_ reply: ReplyFollower) async {
        guard let inference = research.handoffs.removeValue(forKey: reply.runID),
              !reply.stopRequested, !deletedThreadIDs.contains(reply.threadID),
              let question = ResearchRequest.handedOffQuestion(in: reply.message.parts),
              let user = reply.history.last, user.role == .user else { return }
        let session = self.session
        let threadID = reply.threadID
        let resolved = resolvedSettings(for: threads.first { $0.id == threadID })
        var body: [String: Any] = [
            "threadId": threadID,
            "userMessageId": user.id,
            "assistantMessageId": reply.assistantID,
            "inferenceRequest": inference,
        ]
        if !question.isEmpty { body["question"] = question }
        let instructions = ResearchRequest.clipped(
            systemMessage(resolved, threadID: threadID), to: ResearchRequest.instructionsLimit
        )
        if !instructions.isEmpty { body["instructions"] = instructions }
        if var scope = retrievalScope(threadID: threadID) {
            // A run's retrieval sizes its own context.
            scope["context_length"] = nil
            body["ragScope"] = scope
        }
        // Without the account's choices the run would ignore the websites
        // the user blocked, so it does not start.
        guard let account = await researchAccountFields() else {
            if session == self.session {
                banner = "Deep research could not start: the research settings could not be read. Try again."
            }
            return
        }
        body.merge(account) { _, new in new }
        guard session == self.session else { return }
        do {
            let json = try await api.send("POST", "/api/chat/research-runs", body: body, timeout: 60)
            guard session == self.session, let run = ResearchRun(json: json) else { return }
            adoptResearch(run)
            // The reply now shows the run; reading the chat again says so too.
            if var shown = messages.first(where: { $0.id == reply.assistantID }) {
                shown.researchRunID = run.id
                showUpdate(shown)
            }
            followResearch(run.id)
        } catch {
            guard session == self.session else { return }
            report(error, prefix: "Deep research could not start. ")
        }
    }

    /// The model a run uses and how, built like the web app's: the selected
    /// cloud model through its saved connection, or the model loaded here.
    func researchInferenceRequest(threadID: String) -> [String: Any]? {
        let resolved = resolvedSettings(for: threads.first { $0.id == threadID })
        let efforts: Set<String> = ["none", "minimal", "low", "medium", "high", "max", "xhigh"]
        var request: [String: Any] = [:]
        if let cloudModel {
            request["model"] = cloudModel.modelID
            request["providerId"] = cloudModel.providerID
            request["providerType"] = cloudModel.providerType
            request["externalModel"] = cloudModel.modelID
            if let reasoning = cloudModel.reasoning {
                request["supportsReasoning"] = true
                request["supportsReasoningOff"] = reasoning.canTurnOff
                if resolved.reasoningEnabled || !reasoning.canTurnOff {
                    let chosen = resolved.reasoningEffort.flatMap { reasoning.levels.contains($0) ? $0 : nil }
                    let fallback = reasoning.defaultEffort.flatMap { reasoning.levels.contains($0) ? $0 : nil }
                    if let effort = chosen ?? fallback, efforts.contains(effort) { request["reasoningEffort"] = effort }
                } else {
                    request["reasoningEffort"] = "none"
                }
            }
            // The report is sized to the model's published limit, as in the
            // web app, not to a default the provider may reject. Only
            // OpenRouter's catalog publishes it; the web app reads other
            // models' limits from its own table, so those send none.
            if cloudModel.providerType == "openrouter", let published = cloudModel.maxOutputTokens {
                let saved = connections.first { $0.id == cloudModel.providerID }?.maxOutputTokens
                request["maxOutputTokens"] = max(min(published, saved ?? published), 64)
                request["maxOutputTokensFromSavedCap"] = false
                request["maxOutputTokensPublished"] = published
            }
        } else {
            guard let record = modelRecord else { return nil }
            request["model"] = ResearchRequest.pinnedCheckpoint(record.id, variant: record.variant)
            if let status, status.supportsReasoning {
                let style = status.reasoningStyle
                let requested = status.reasoningAlwaysOn
                    || (resolved.reasoningEnabled && resolved.reasoningEffort != "none")
                if style == "enable_thinking" || style == "enable_thinking_effort" {
                    request["enableThinking"] = requested
                }
                if requested, style == "reasoning_effort" || style == "enable_thinking_effort" {
                    let levels = status.reasoningEffortLevels
                    let chosen = resolved.reasoningEffort.flatMap { levels.contains($0) ? $0 : nil }
                    let fallback = status.reasoningEffortDefault.flatMap { levels.contains($0) ? $0 : nil }
                    if let effort = chosen ?? fallback, efforts.contains(effort) { request["reasoningEffort"] = effort }
                }
            }
        }
        if let temperature = resolved.sampling[.temperature], (0...2).contains(temperature) {
            request["temperature"] = temperature
        }
        // A connection is not sent top-p 1, which means off, as in chat requests.
        if let topP = resolved.sampling[.topP], topP > 0, cloudModel == nil ? topP <= 1 : topP < 1 {
            request["topP"] = topP
        }
        if let maxTokens = resolved.maxTokens, maxTokens > 0 { request["maxTokens"] = min(8192, maxTokens) }
        return request
    }

    /// The account's research choices, read fresh so a change made in the
    /// web app applies to the next run. `nil` when they cannot be read.
    private func researchAccountFields() async -> [String: Any]? {
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            if let json = try? await api.send("GET", "/api/chat/settings", timeout: 20) {
                return ResearchRequest.accountFields(json["settings"])
            }
        }
        return nil
    }

    // MARK: Picking runs up

    /// Reads where the chat's research stands: on opening it, on returning
    /// to the app and when another device changed it. Follows a run that is
    /// still going, and reads the runs of research replies once so a stopped
    /// or failed one can be retried.
    func refreshResearch(threadID: String, messages all: [ChatMessage]) {
        guard research.supported else { return }
        let session = self.session
        Task {
            let json: JSONValue
            do {
                json = try await api.send(
                    "GET", "/api/chat/research-runs/active",
                    query: [URLQueryItem(name: "threadId", value: threadID)], timeout: 20
                )
            } catch APIError.server(let status, _) where status == 404 || status == 405 {
                if session == self.session { research.supported = false }
                return
            } catch {
                return
            }
            guard session == self.session else { return }
            if json["hasRun"].bool == true {
                research.spentThreadIDs.insert(threadID)
            } else {
                research.spentThreadIDs.remove(threadID)
            }
            let active = json["runs"].array.compactMap(ResearchRun.init(json:))
            for run in active {
                adoptResearch(run)
                followResearch(run.id)
            }
            let activeIDs = Set(active.map(\.id))
            let unknown = Set(all.compactMap(\.researchRunID)).filter { id in
                !activeIDs.contains(id) && !(research.runs[id]?.isTerminal ?? false)
            }
            for id in unknown {
                guard let json = try? await api.send(
                    "GET", "/api/chat/research-runs/\(Self.pathComponent(id))", timeout: 20
                ), session == self.session, let run = ResearchRun(json: json) else { continue }
                adoptResearch(run)
                followResearch(run.id)
            }
        }
    }

    /// Keeps the newest report of a run. The server sends one snapshot with
    /// every event of a batch; an equal one is not written, so the
    /// transcript is not redrawn for it.
    private func adoptResearch(_ run: ResearchRun) {
        if let known = research.runs[run.id], !run.isNewer(than: known) { return }
        if research.runs[run.id] != run { research.runs[run.id] = run }
        if let draft = research.planDrafts[run.id],
           draft.revision != run.planRevision || run.status != "awaiting_approval" {
            research.planDrafts[run.id] = nil
        }
        if research.planDrafts[run.id] == nil, SavedResearchPlans.contains(run.id) {
            settleSavedPlanDraft(run.id)
        }
        if run.isTerminal {
            research.activity[run.id] = nil
            if run.spendsChat {
                research.spentThreadIDs.insert(run.threadID)
            } else {
                research.spentThreadIDs.remove(run.threadID)
            }
        }
    }

    // MARK: Following a run

    /// Reads a run's events until it ends, one reader per run.
    func followResearch(_ id: String) {
        guard let run = research.runs[id], !run.isTerminal, research.followers[id] == nil else { return }
        let session = self.session
        research.followers[id] = Task { [weak self] in
            await self?.readResearchEvents(id, session: session)
        }
    }

    private func readResearchEvents(_ id: String, session: UUID) async {
        let path = "/api/chat/research-runs/\(Self.pathComponent(id))"
        var failures = 0
        while !Task.isCancelled, session == self.session, let run = research.runs[id], !run.isTerminal {
            do {
                // The server sends a keep-alive every 15 seconds, so a longer
                // silence is a dropped connection, as after the app was away.
                let events = Self.decodedResearchEvents(
                    api.events("\(path)/events?after=\(run.lastEventSeq)", body: [String: Any](), timeout: 45)
                )
                var heard = false
                for try await event in events {
                    guard session == self.session else { return }
                    if let event { applyResearchEvent(event, runID: id) }
                    heard = true
                    failures = 0
                }
                // A stream that closes at once is not retried at once.
                if !heard { failures += 1 }
            } catch {
                if Task.isCancelled || session != self.session { return }
                if Self.researchGone(error) { return forgetResearch(id, after: error) }
                failures += 1
            }
            guard !Task.isCancelled, session == self.session else { return }
            // The stream ended or dropped: ask where the run stands.
            do {
                if let fresh = ResearchRun(json: try await api.send("GET", path, timeout: 20)) {
                    guard session == self.session else { return }
                    adoptResearch(fresh)
                }
            } catch {
                if Task.isCancelled || session != self.session { return }
                if Self.researchGone(error) { return forgetResearch(id, after: error) }
                failures += 1
            }
            if failures > 0, research.runs[id]?.isTerminal == false {
                // Half a second, doubling up to eight, as in the web app.
                try? await Task.sleep(for: .seconds(min(8, 0.5 * pow(2, Double(failures - 1)))))
            }
        }
        guard !Task.isCancelled, session == self.session else { return }
        research.followers[id] = nil
        if let run = research.runs[id], run.isTerminal { researchEnded(run) }
    }

    /// The run's events, decoded off the main actor in the order they came:
    /// one element per event, `nil` for one that is not read.
    private nonisolated static func decodedResearchEvents(
        _ events: AsyncThrowingStream<ServerSentEvent, Error>
    ) -> AsyncThrowingStream<ResearchEvent?, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    for try await event in events { continuation.yield(ResearchEvent(event)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Takes the run snapshot most events carry, and what the run is doing
    /// from its model-call events.
    private func applyResearchEvent(_ event: ResearchEvent, runID: String) {
        if let run = event.run { adoptResearch(run) }
        var live = research.activity[runID]
        switch event.name {
        case "phase.started":
            live = ResearchRun.phaseTitle(event.phase)
        case "phase.progress":
            if let label = event.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                live = "\(ResearchRun.phaseTitle(event.phase)) · \(label)"
            }
        case "phase.ended":
            live = nil
        default:
            break
        }
        if research.activity[runID] != live { research.activity[runID] = live }
    }

    /// The report or the outcome is in the reply now: the open chat is read
    /// again to show it.
    private func researchEnded(_ run: ResearchRun) {
        guard run.threadID == currentThreadID, !isLoadingMessages else { return }
        Task { await reloadMessages(for: run.threadID, showSpinner: false) }
    }

    private func forgetResearch(_ id: String, after error: Error) {
        research.followers[id] = nil
        research.runs[id] = nil
        research.activity[id] = nil
        research.planDrafts[id] = nil
        // Only a deleted run drops its saved edit: one an ended session or
        // Cloudflare Access cut off comes back once signed in again.
        if case .server(404, _)? = error as? APIError, SavedResearchPlans.contains(id) {
            settleSavedPlanDraft(id)
        }
    }

    /// The run or its chat was deleted, or the session ended.
    private static func researchGone(_ error: Error) -> Bool {
        switch error as? APIError {
        case .server(let status, _)?: return status == 404 || status == 401 || status == 403
        case .sessionExpired?, .cloudflareAccessRequired?, .passwordChangeRequired?: return true
        default: return false
        }
    }

    // MARK: Plan, stop and retry

    /// The plan edited here for the run's current plan, if any.
    func researchPlanDraft(for run: ResearchRun) -> ResearchPlanDraft? {
        research.planDrafts[run.id].flatMap { $0.revision == run.planRevision ? $0 : nil }
    }

    /// Keeps an edited plan for the approval; one equal to the server's is
    /// no edit. False when the plan it edits is no longer the one to approve.
    func saveResearchPlanDraft(_ draft: ResearchPlanDraft, runID: String) -> Bool {
        guard let run = research.runs[runID], run.status == "awaiting_approval",
              draft.revision == run.planRevision else { return false }
        research.planDrafts[runID] = draft == ResearchPlanDraft(run) ? nil : draft
        let session = self.session
        Task {
            guard let scope = await temporaryChatScope(), session == self.session else { return }
            SavedResearchPlans.set(research.planDrafts[runID], runID: runID, in: scope)
        }
        return true
    }

    /// A run with no edited plan in memory: the one an earlier launch kept
    /// is shown again while that plan still waits for approval, and is
    /// dropped once the run was approved, replanned, stopped or is gone.
    private func settleSavedPlanDraft(_ runID: String) {
        let session = self.session
        Task {
            guard let scope = await temporaryChatScope(), session == self.session,
                  research.planDrafts[runID] == nil else { return }
            if let saved = SavedResearchPlans.draft(runID, in: scope), let run = research.runs[runID],
               run.status == "awaiting_approval", saved.revision == run.planRevision {
                research.planDrafts[runID] = saved
            } else {
                SavedResearchPlans.set(nil, runID: runID, in: scope)
            }
        }
    }

    /// Starts the research with the plan as the server wrote it or, as in
    /// the web app, saves the plan edited here first and approves that.
    func approveResearch(_ run: ResearchRun) {
        guard let draft = researchPlanDraft(for: run) else {
            guard let hash = run.planHash else { return }
            performResearchAction(run, "approve", body: ["planRevision": run.planRevision, "planHash": hash],
                                  failure: "Couldn't start the research. ")
            return
        }
        let session = self.session
        performResearchAction(run, "approve", failure: "Couldn't start the research. ") { [self] in
            let json = try await api.send(
                "PUT", "/api/chat/research-runs/\(Self.pathComponent(run.id))/plan",
                body: ["plan": draft.json, "expectedRevision": run.planRevision], timeout: 30
            )
            guard session == self.session else { throw CancellationError() }
            guard let saved = ResearchRun(json: json), let hash = saved.planHash else { throw APIError.invalidResponse }
            adoptResearch(saved)
            return ["planRevision": saved.planRevision, "planHash": hash]
        }
    }

    func stopResearch(_ run: ResearchRun) {
        performResearchAction(run, "cancel", body: nil, failure: "Couldn't stop the research. ")
    }

    /// Runs a stopped or failed run again with the account's current
    /// research choices and, as in the web app, the model loaded here.
    func retryResearch(_ run: ResearchRun) {
        let session = self.session
        Task {
            // Choices that cannot be read are left out, so the server keeps
            // the ones the run was made with.
            var body = await researchAccountFields() ?? [:]
            body["mcpSources"] = nil
            if cloudModel == nil, let inference = researchInferenceRequest(threadID: run.threadID) {
                body["inferenceRequest"] = inference
            }
            guard session == self.session else { return }
            performResearchAction(run, "retry", body: body, failure: "Couldn't retry the research. ")
        }
    }

    private func performResearchAction(_ run: ResearchRun, _ action: String, body: [String: Any]?, failure: String) {
        performResearchAction(run, action, failure: failure) { body }
    }

    /// Sends a run's action with the body `prepare` makes, which may send
    /// its own request first.
    private func performResearchAction(
        _ run: ResearchRun, _ action: String, failure: String,
        prepare: @escaping () async throws -> [String: Any]?
    ) {
        guard research.pendingRunIDs.insert(run.id).inserted else { return }
        let session = self.session
        Task {
            defer { if session == self.session { research.pendingRunIDs.remove(run.id) } }
            do {
                let body = try await prepare()
                let json = try await api.send(
                    "POST", "/api/chat/research-runs/\(Self.pathComponent(run.id))/\(action)", body: body, timeout: 30
                )
                guard session == self.session, let fresh = ResearchRun(json: json) else { return }
                Haptics.tap()
                adoptResearch(fresh)
                if fresh.isTerminal {
                    researchEnded(fresh)
                } else {
                    followResearch(fresh.id)
                }
            } catch {
                guard session == self.session else { return }
                report(error, prefix: failure)
            }
        }
    }

    /// Forgets the account's research state on sign-out or a server change.
    /// Runs keep going on the server.
    func resetResearch() {
        for follower in research.followers.values { follower.cancel() }
        research.followers = [:]
        research.handoffs = [:]
        research.runs = [:]
        research.activity = [:]
        research.spentThreadIDs = []
        research.pendingRunIDs = []
        research.planDrafts = [:]
        research.supported = true
    }
}
