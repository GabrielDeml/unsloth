// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import UIKit

// Replies are written by the server as "chat runs" (/api/inference/chat-runs),
// the way the web app sends them: the server generates the reply and keeps
// every chunk in an event log, so the reply keeps going when the phone locks,
// iOS suspends the app, or the user opens another chat. The phone reads the
// log from a cursor and can pick it up again from where it stopped.
//
// The server never writes the reply's text into chat history; it only keeps
// the run's status on the reply's row. Whichever client reads the run to its
// end saves the final text into that row ("settles" it), once. The server
// accepts that save only in the shape the web app writes, and refuses a
// second, different one, so a reply is never saved twice.
//
// Turns the server cannot run on its own (photos in the turn, an older
// server) go out on the live /v1/chat/completions stream as before.

// MARK: - Run state

/// A server-owned chat run as the server reports it.
struct ChatRunSnapshot: Equatable {
    var id: String
    var status: String
    var lastEventSeq: Int
    var error: String?
    var createdAt: Date?
    var startedAt: Date?
    var completedAt: Date?

    init?(json: JSONValue) {
        guard let id = json["id"].string, let status = json["status"].string else { return nil }
        self.id = id
        self.status = status
        lastEventSeq = json["lastEventSeq"].int ?? 0
        error = json["error"].string
        createdAt = Date(milliseconds: json["createdAt"].double)
        startedAt = Date(milliseconds: json["startedAt"].double)
        completedAt = Date(milliseconds: json["completedAt"].double)
    }

    var isTerminal: Bool { ["cancelled", "completed", "failed"].contains(status) }
}

/// Everything a new reply needs to go out.
struct ReplyRequest {
    var thread: ChatThread
    var unsavedUserMessage: ChatMessage?
    var userMessageID: String
    /// For a new turn, built when it is sent and again by `produceReply`
    /// just before it goes out.
    var payload: [String: Any]
    var carriesImages: Bool
    var firstQuestion: String?
    /// The generated picture this turn changes, put back when the payload is built again.
    var imageEdit: ImageEditReference?
}

/// One reply this device is writing or following. Owned by `ChatStore` and
/// only used on the main actor.
@MainActor
final class ReplyFollower {
    let threadID: String
    /// The server run's id, which is also the cancel id of a live stream.
    let runID: String
    /// Sent from this device, as opposed to picked up from the server.
    let startedHere: Bool
    /// The conversation the reply answers, as it was shown when sent.
    let history: [ChatMessage]
    /// The reply as received so far.
    var message: ChatMessage
    var accumulator = StreamAccumulator()
    /// Sequence number of the last run event applied.
    var cursor = 0
    var run: ChatRunSnapshot?
    /// The reply went out on a live stream instead of as a server run.
    var isLive = false
    /// The stopped reply this one resumes, when it is a continuation.
    var continuation: ContinuationSeed?
    var stopRequested = false
    var task: Task<Void, Never>?
    var connection: Task<Void, Error>?
    var reconnectRequested = false
    var failures = 0
    /// A reply picked up from the server is shown once its replay reaches
    /// this event, so it does not visibly rewind and play back.
    var catchUpSeq = 0
    /// The app left the foreground while the reply was followed.
    var followedWhileAway = false
    var lastPublish = Date.distantPast
    var publishScheduled = false
    var checkedApprovals = Set<String>()
    /// The final save did not reach the server; the next load of the chat
    /// picks the run up again and retries it.
    var saveFailed = false
    /// The model the reply was sent to, which its context figures belong to.
    var modelID: String?
    /// Its quantization: two of one repository can be loaded side by side.
    var modelVariant: String?
    /// Whether pictures may be looked up for what the reply lists once it
    /// ends, and that lookup while it runs (see ChatStore+SubjectPictures).
    var looksUpPictures = false
    var pictureLookup: Task<JSONValue, Error>?

    var assistantID: String { message.id }

    /// The run has ended and every one of its events has been read.
    var hasReadToEnd: Bool { run.map { $0.isTerminal && cursor >= $0.lastEventSeq } ?? false }

    init(threadID: String, runID: String, message: ChatMessage, history: [ChatMessage], startedHere: Bool) {
        self.threadID = threadID
        self.runID = runID
        self.message = message
        self.history = history
        self.startedHere = startedHere
    }
}

extension ChatStore {
    // MARK: Replies in progress

    /// Chats with a reply in progress: followed here, or reported by the
    /// server (which knows about replies from the models it runs itself).
    var replyingThreadIDs: Set<String> {
        Set(replies.values.map(\.threadID)).union(serverReplyingThreadIDs).union(researchingThreadIDs)
    }

    func register(_ reply: ReplyFollower) {
        cancelPictureLookups(in: reply.threadID)
        replies[reply.assistantID] = reply
        replyChanges[reply.threadID, default: 0] += 1
        reply.accumulator.sandboxSession = sandboxSessionID(for: reply.threadID)
        updateBackgroundWork()
    }

    /// Whether the reply still belongs to this session and chat. Sign-out,
    /// a server change and deleting the chat drop it.
    func owns(_ reply: ReplyFollower) -> Bool {
        replies[reply.assistantID] === reply || settlingReplies[reply.assistantID] === reply
    }

    /// The reply has stopped streaming; it is kept until its final save lands.
    private func beginSettling(_ reply: ReplyFollower) {
        replies[reply.assistantID] = nil
        settlingReplies[reply.assistantID] = reply
        finishedRunIDs.insert(reply.runID)
        serverReplyingThreadIDs.remove(reply.threadID)
        withdrawApprovals(ofReply: reply.assistantID)
    }

    private func endReply(_ reply: ReplyFollower) {
        guard owns(reply) else { return }
        replies[reply.assistantID] = nil
        settlingReplies[reply.assistantID] = nil
        withdrawApprovals(ofReply: reply.assistantID)
        replyChanges[reply.threadID, default: 0] += 1
        if reply.saveFailed {
            finishedRunIDs.remove(reply.runID)
        } else {
            finishedRunIDs.insert(reply.runID)
        }
        updateBackgroundWork()
        followUpAfterReply(reply)
        readAloudIfWanted(reply)
    }

    /// Stops following every reply of a deleted chat. The server cancels the
    /// chat's runs itself when it deletes it.
    func abandonReplies(in threadID: String) {
        for reply in Array(replies.values) + Array(settlingReplies.values) where reply.threadID == threadID {
            replies[reply.assistantID] = nil
            settlingReplies[reply.assistantID] = nil
            withdrawApprovals(ofReply: reply.assistantID)
            if reply.isLive { postLiveCancel(reply.runID) }
            reply.task?.cancel()
        }
        updateBackgroundWork()
    }

    /// Forgets every reply on sign-out or a server change. Runs keep going on
    /// the server and are picked up again by whoever opens their chat.
    func abandonAllReplies() {
        for reply in Array(replies.values) + Array(settlingReplies.values) {
            reply.task?.cancel()
        }
        replies = [:]
        settlingReplies = [:]
        serverReplyingThreadIDs = []
        finishedRunIDs = []
        pendingOpenThreadID = nil
        session = UUID()
        releaseBackgroundTask()
    }

    /// Back in the foreground: connections to the server may have died while
    /// the app was suspended, so every followed run reconnects from its cursor.
    func resumeReplies() {
        for reply in replies.values where !reply.isLive {
            reply.followedWhileAway = true
            reply.failures = 0
            reply.reconnectRequested = true
            reply.connection?.cancel()
        }
        updateBackgroundWork()
    }

    /// Asks the server which chats are writing a reply right now.
    func refreshReplyingThreads() async {
        let session = self.session
        guard let json = try? await api.send("GET", "/api/inference/active-generations", timeout: 15),
              session == self.session else { return }
        let ids = Set(json["thread_ids"].stringArray)
        if ids != serverReplyingThreadIDs { serverReplyingThreadIDs = ids }
    }

    /// Opens a chat by id, now or as soon as the chat list has it.
    func openThread(id: String) {
        guard let thread = threads.first(where: { $0.id == id }) else {
            pendingOpenThreadID = id
            return
        }
        pendingOpenThreadID = nil
        if thread.id != currentThreadID { open(thread) }
    }

    // MARK: Stopping

    /// Stops the open chat's reply. A server run is cancelled by its id, so
    /// this also stops a reply started on another device. What was written
    /// so far is kept.
    func stop() {
        guard let currentThreadID,
              let reply = replies.values.first(where: { $0.threadID == currentThreadID }) else { return }
        reply.stopRequested = true
        if reply.isLive {
            reply.task?.cancel()
            postLiveCancel(reply.runID)
        } else if reply.run != nil || !reply.startedHere {
            Task { await cancelRun(reply) }
        }
        // Otherwise the run is still being created; it is cancelled as soon
        // as the server confirms it.
    }

    private func cancelRun(_ reply: ReplyFollower) async {
        do {
            try await api.send(
                "POST", "/api/inference/chat-runs/\(Self.pathComponent(reply.runID))/cancel", timeout: 20
            )
        } catch APIError.server(404, _) {
            // The run is gone already; there is nothing left to stop.
        } catch {
            guard owns(reply) else { return }
            report(error, prefix: "Couldn't stop the reply. ")
        }
    }

    private func postLiveCancel(_ cancelID: String) {
        Task { [api] in
            _ = try? await api.send("POST", "/api/inference/cancel", body: ["cancel_id": cancelID], timeout: 10)
        }
    }

    // MARK: Sending

    private enum Admission {
        case run(ChatRunSnapshot)
        case liveStream
        case failed(Error)
    }

    /// Writes the turn to history, then has the server start the reply.
    /// Meanwhile what the server adds to the request (AGENTS.md, the
    /// project's instructions, retrieval) is read again, and the request is
    /// built from it.
    func produceReply(_ reply: ReplyFollower, request: ReplyRequest) async {
        var request = request
        let thread = request.thread
        // Stop ends the wait for the reads.
        let stopped: @MainActor () -> Bool = { [weak reply] in reply?.stopRequested ?? true }
        let context = Task { await refreshReplyContext(threadID: thread.id, endedBy: stopped) }
        // A model just picked from those loaded: the request describes it, not the one before.
        let answering = Task { await readAnsweringModelStatus() }
        if studioToolsOn { Task { await refreshToolCallsPaused() } }
        let onDevice = OnDeviceModels.answers(request.payload)
        // History writes are ordered: thread, then the user turn, then the reply.
        // The thread is created again on a later turn if an earlier
        // attempt did not reach the server; the server treats it as an update.
        if !onDevice, unsyncedThreadIDs.contains(thread.id) {
            let created = await persist {
                try await self.createOnServer(thread)
            }
            if created {
                unsyncedThreadIDs.remove(thread.id)
                fileCreatedChats()
            }
        }
        if onDevice {
            // A reply written here does not wait for the server. The same
            // queue saves the chat and the question ahead of every copy of
            // the reply.
            if let user = request.unsavedUserMessage { unsavedMessages[user.id] = user }
            Task {
                if let error = await saveUnsavedMessages(in: thread.id) {
                    report(error, prefix: "Couldn't save to chat history. ")
                }
            }
        } else if let user = request.unsavedUserMessage {
            await saveMessage(user)
        } else if let error = await saveUnsavedMessages(in: thread.id) {
            // A question asked again after its save failed: the run needs it.
            report(error, prefix: "Couldn't save to chat history. ")
        }
        await context.value
        await answering.value
        guard owns(reply) else { return }
        guard !reply.stopRequested else { return finishUnsent(reply, error: nil) }
        // The request is built again from what was read, unless another
        // model was selected meanwhile (opening another chat does that): the
        // reply then goes to the model it was sent to, as built at the tap.
        if modelRecord?.id == reply.modelID, modelRecord?.variant == reply.modelVariant {
            request.payload = completionPayload(
                history: reply.history, cancelID: reply.runID, threadID: thread.id, imageEdit: request.imageEdit
            )
        }

        // A model on this device never runs on the server.
        if !request.carriesImages, !onDevice {
            switch await admit(reply, request: request) {
            case .run(let run):
                await followProducedRun(reply, run: run, request: request)
                return
            case .failed(let error):
                return finishUnsent(reply, error: error)
            case .liveStream:
                guard owns(reply) else { return }
                guard !reply.stopRequested else { return finishUnsent(reply, error: nil) }
            }
        }
        await streamLive(reply, request: request)
    }

    /// Creates the server run. The request is safe to repeat: the server
    /// returns the same run for the same id.
    private func admit(_ reply: ReplyFollower, request: ReplyRequest) async -> Admission {
        var payload = request.payload
        for field in runFieldsRefused { payload[field] = nil }
        var body: [String: Any] = [
            "runId": reply.runID,
            "threadId": reply.threadID,
            "userMessageId": request.userMessageID,
            "assistantMessageId": reply.assistantID,
            "requestPayload": payload,
        ]
        var failures = 0
        while true {
            reply.reconnectRequested = false
            do {
                // The server holds the request while a model is loading.
                let json = try await api.send("POST", "/api/inference/chat-runs", body: body, timeout: 1800)
                guard let run = ChatRunSnapshot(json: json) else { return .failed(APIError.invalidResponse) }
                return .run(run)
            } catch APIError.server(let status, let message) where Self.runsOnLiveStream(status: status, message: message) {
                // An older server names the fields it does not know. The
                // live stream would ignore them too, so the run is asked for
                // again without them: a reply the server owns keeps going
                // while the phone is locked, a live stream does not.
                let unknown = Self.unknownRunFields(in: message).filter { payload[$0] != nil }
                guard !unknown.isEmpty, owns(reply), !reply.stopRequested else { return .liveStream }
                runFieldsRefused.formUnion(unknown)
                for field in unknown { payload[field] = nil }
                body["requestPayload"] = payload
            } catch {
                guard owns(reply) else { return .failed(CancellationError()) }
                if reply.stopRequested {
                    // The server may have created the run before its answer
                    // was lost, so it is cancelled by its id and left for the
                    // next load of the chat to save.
                    await cancelRun(reply)
                    reply.saveFailed = true
                    return .failed(CancellationError())
                }
                guard !Self.isPermanent(error), failures < 3 else { return .failed(error) }
                failures += 1
                await pause(Self.backoff(failures), for: reply)
            }
        }
    }

    /// Refusals after which the web app sends the turn on the live stream:
    /// a server without chat runs, a chat or question the server does not
    /// have yet, and requests it will not keep on disk.
    private static func runsOnLiveStream(status: Int, message: String) -> Bool {
        if status == 404 || status == 405 { return true }
        guard status == 400 else { return false }
        return message.hasPrefix("Unsupported durable request fields:") || [
            "Media chat runs use the legacy streaming path",
            "Credentials cannot be persisted",
            "This connection's chat runs use the legacy streaming path",
            "Tool-enabled chat runs use the legacy streaming path",
            "userMessageId must identify a user message in the thread",
        ].contains(message)
    }

    /// The optional request fields a refusal names. A field the turn cannot
    /// do without is never dropped; such a turn goes out on the live stream.
    private static func unknownRunFields(in message: String) -> [String] {
        let prefix = "Unsupported durable request fields:"
        guard message.hasPrefix(prefix) else { return [] }
        let required: Set<String> = ["model", "messages", "stream"]
        return message.dropFirst(prefix.count)
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !required.contains($0) }
    }

    /// A reply that never started: dropped, or kept on screen with its error.
    private func finishUnsent(_ reply: ReplyFollower, error: Error?) {
        guard owns(reply) else { return }
        endReply(reply)
        forgetUnsavedHead(reply.assistantID, threadID: reply.threadID, fallback: reply.history.last?.id)
        guard let error, !(error is CancellationError) else {
            removeShown(reply.assistantID)
            return
        }
        var failed = reply.message
        failed.isStreaming = false
        failed.activity = nil
        if case APIError.server(409, let message) = error,
           message == "This thread already has an active generation" {
            failed.errorText = "This chat is already writing a reply, maybe on another device. "
                + "Wait for it to finish, then try again."
        } else {
            failed.errorText = replyFailureText((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            reportFailure(error, of: failed)
        }
        unsavedReplyIDs.insert(failed.id)
        showUpdate(failed)
    }

    private func followProducedRun(_ reply: ReplyFollower, run: ChatRunSnapshot, request: ReplyRequest) async {
        reply.run = run
        reply.looksUpPictures = Self.mayLookUpPictures(payload: request.payload, history: reply.history)
        // The server stamped the reply's row; later turns are ordered after it.
        if let createdAt = run.createdAt {
            reply.message.createdAt = createdAt
            showUpdate(reply.message)
        }
        if reply.stopRequested { await cancelRun(reply) }
        var title: Task<Void, Never>?
        let finished = await followAndSettle(reply) { finished in
            guard reply.run?.status == "completed" else { return }
            title = startTitle(threadID: request.thread.id, question: request.firstQuestion, reply: finished)
        }
        if finished != nil, !deletedThreadIDs.contains(request.thread.id) {
            await touchThread(request.thread.id)
        }
        await title?.value
    }

    /// The live stream: what the app did before chat runs. It cannot be
    /// picked up again, so it is saved from here while it streams and when
    /// it ends.
    func streamLive(_ reply: ReplyFollower, request: ReplyRequest) async {
        reply.isLive = true
        reply.looksUpPictures = Self.mayLookUpPictures(payload: request.payload, history: reply.history)
        let seeded = reply.continuation.map { _ in reply.accumulator.parts(final: true) }
        let checkpoints = saveWhileStreaming(reply, seeded: seeded)
        let (outcome, streamed) = await runStream(payload: request.payload, reply: reply)
        checkpoints.cancel()
        guard owns(reply) else { return }
        var finished = streamed
        beginSettling(reply)
        let thread = request.thread
        if let seed = reply.continuation, outcome.error != nil || outcome.cancelled,
           reply.accumulator.parts(final: true) == seeded {
            // The continuation added nothing, so it is not a new version: the
            // stopped reply it resumed is shown again.
            removeShown(finished.id)
            forgetUnsavedHead(finished.id, threadID: thread.id, fallback: seed.partialID)
            if thread.id == currentThreadID, messages.last?.id == reply.history.last?.id {
                showBranch(of: seed.partialID)
            }
            endReply(reply)
            if let error = outcome.error { report(error) }
            return
        }
        // As in the web app, a reply cut off by an error can be continued.
        if outcome.error != nil, !finished.isEmpty, finished.incompleteReason == nil {
            finished.incompleteReason = "interrupted"
        }
        reply.message = finished
        if finished.isEmpty, outcome.error == nil {
            removeShown(finished.id)
        } else {
            // An empty reply only shows its error; it is not saved below.
            if finished.isEmpty { unsavedReplyIDs.insert(finished.id) }
            showUpdate(finished)
        }
        if finished.isEmpty {
            forgetUnsavedHead(finished.id, threadID: thread.id, fallback: reply.history.last?.id)
        }
        guard !deletedThreadIDs.contains(thread.id) else { return endReply(reply) }
        let completed = outcome.error == nil && !outcome.cancelled
        let title = completed ? startTitle(threadID: thread.id, question: request.firstQuestion, reply: finished) : nil
        if !finished.isEmpty {
            finished = await addingSubjectPictures(to: finished, of: reply, completed: completed)
            // Sign-out, a server change or deleting the chat during the lookup drops the reply.
            guard owns(reply) else { return }
            // A copy saved while streaming must not land after this one.
            await checkpoints.value
            await saveMessage(finished)
            if unsavedMessages[finished.id] == nil { partlySavedReplyIDs.remove(finished.id) }
        }
        await touchThread(thread.id)
        endReply(reply)

        if let error = outcome.error { reportFailure(error, of: finished) }
        await title?.value
        if !outcome.cancelled { notifyIfAway(reply, finished: finished) }
    }

    /// Saves a live stream's reply every few seconds while it streams, and
    /// when the app leaves the foreground, as the web app does, so quitting
    /// the app or a crash keeps what was written. Each copy is marked
    /// interrupted, which is how the reply reopens on either app if its
    /// final save never comes.
    private func saveWhileStreaming(_ reply: ReplyFollower, seeded: [MessagePart]?) -> Task<Void, Never> {
        Task { [weak self] in
            var saved: [MessagePart]?
            var asked = self?.liveSaveRequests ?? 0
            while !Task.isCancelled {
                // Eight seconds, or sooner when the app leaves the foreground.
                for _ in 0..<8 {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let now = self?.liveSaveRequests else { return }
                    if now != asked { asked = now; break }
                }
                guard !Task.isCancelled, let self, self.replies[reply.assistantID] === reply,
                      !self.deletedThreadIDs.contains(reply.threadID) else { return }
                let parts = reply.accumulator.parts(final: true)
                // A continuation that has added nothing yet is not a new version.
                guard parts != seeded else { continue }
                var partial = reply.message
                partial.parts = reply.continuation.map { $0.merged(parts) } ?? parts
                guard !partial.isEmpty, partial.parts != saved else { continue }
                partial.isStreaming = false
                partial.activity = nil
                partial.incompleteReason = "interrupted"
                // The chat and the question go first, through the usual
                // retry. The copy itself is not queued for a retry: a stale
                // copy sent late could land after the final save.
                guard await self.saveUnsavedMessages(in: reply.threadID) == nil,
                      !self.unsyncedThreadIDs.contains(reply.threadID), !Task.isCancelled else { continue }
                let path = "/api/chat/threads/\(Self.pathComponent(reply.threadID))/messages/\(Self.pathComponent(reply.assistantID))"
                // Not cancelled with the loop, so the final save can wait for it.
                let put = Task { [api = self.api] in
                    // Sign-out, a server change or deleting the chat while
                    // the question was saved drops the copy.
                    guard self.replies[reply.assistantID] === reply else { throw CancellationError() }
                    return try await api.send("PUT", path, body: partial.storagePayload)
                }
                if (try? await put.value) != nil {
                    saved = partial.parts
                    self.partlySavedReplyIDs.insert(reply.assistantID)
                }
            }
        }
    }

    /// Titles a new chat from its first reply as soon as the reply's text
    /// is final; the picture lookup that may follow adds no text.
    private func startTitle(threadID: String, question: String?, reply: ChatMessage) -> Task<Void, Never>? {
        guard pendingTitleThreads.contains(threadID), !deletedThreadIDs.contains(threadID) else { return nil }
        return Task { await generateTitle(for: threadID, question: question, reply: reply.text) }
    }

    /// A failed reply shows its error inside the reply, so the banner says
    /// it only when that reply is not on screen.
    private func reportFailure(_ error: Error, of reply: ChatMessage) {
        let endsSession = (error as? APIError).map {
            [.cloudflareAccessRequired, .passwordChangeRequired, .sessionExpired].contains($0)
        } ?? false
        guard endsSession || reply.threadID != currentThreadID
            || !messages.contains(where: { $0.id == reply.id }) else { return }
        report(error)
    }

    // MARK: Picking up replies

    /// Follows replies the server is writing, or finished without a client
    /// saving them: started on another device, or here before iOS closed
    /// the app. Each is replayed from the start and then saved. A reply on
    /// another branch than the one shown brings its branch on screen, since
    /// versions cannot be switched while it runs.
    func recoverReplies(in all: [ChatMessage], threadID: String) {
        var hidden: String?
        for message in all where message.role == .assistant {
            guard let runID = message.unsettledRunID, replies[message.id] == nil,
                  settlingReplies[message.id] == nil, !finishedRunIDs.contains(runID) else { continue }
            var shown = message
            shown.isStreaming = true
            let reply = ReplyFollower(
                threadID: threadID, runID: runID, message: shown, history: [], startedHere: false
            )
            register(reply)
            if !showUpdate(shown) { hidden = message.id }
            reply.task = Task { [weak self] in
                _ = await self?.followAndSettle(reply)
            }
        }
        if let hidden, !messages.contains(where: { replies[$0.id] != nil }) {
            showBranch(of: hidden)
        }
        // The reply the server reported had already ended when the chat
        // was opened. Dropped now, while the chat is on screen, so it is
        // not marked unread later for a reply that was read here.
        if threadID == currentThreadID, serverReplyingThreadIDs.contains(threadID),
           !replies.values.contains(where: { $0.threadID == threadID }) {
            serverReplyingThreadIDs.remove(threadID)
        }
    }

    // MARK: Following a run

    /// Reads a run to its end, then saves the final reply. Returns the
    /// finished reply, or nil when it could not be followed to the end.
    /// `whenFinal` gets the reply as soon as its text is final, before any
    /// picture lookup.
    private func followAndSettle(
        _ reply: ReplyFollower, whenFinal: (ChatMessage) -> Void = { _ in }
    ) async -> ChatMessage? {
        let failure = await readRunEvents(reply)
        guard owns(reply) else { return nil }
        beginSettling(reply)
        if let failure {
            var partial = finalized(reply)
            if case APIError.server(404, _) = failure {
                partial.errorText = "The server no longer has this reply. Use Regenerate to try again."
            } else {
                partial.errorText = (failure as? LocalizedError)?.errorDescription ?? failure.localizedDescription
                reportFailure(failure, of: partial)
            }
            // Once signed in again, the next load of the chat follows the run again.
            if let error = failure as? APIError,
               [.cloudflareAccessRequired, .passwordChangeRequired, .sessionExpired].contains(error) {
                reply.saveFailed = true
            }
            showUpdate(partial)
            endReply(reply)
            return nil
        }
        var finished = finalized(reply)
        reply.message = finished
        showUpdate(finished)
        whenFinal(finished)
        finished = await addingSubjectPictures(to: finished, of: reply, completed: reply.run?.status == "completed")
        if owns(reply), !deletedThreadIDs.contains(reply.threadID), let saved = await settle(reply, finished: finished) {
            finished = saved
            reply.message = saved
            if owns(reply) { showUpdate(finished) }
        }
        guard owns(reply) else { return nil }
        endReply(reply)
        if reply.run?.status != "cancelled" { notifyIfAway(reply, finished: finished) }
        return finished
    }

    /// Reads the run's events from the cursor on until the run has ended,
    /// reconnecting after a drop. Returns why it stopped early, if it did.
    private func readRunEvents(_ reply: ReplyFollower) async -> Error? {
        let runPath = "/api/inference/chat-runs/\(Self.pathComponent(reply.runID))"
        while owns(reply), !Task.isCancelled {
            let start = reply.cursor
            reply.reconnectRequested = false
            let connection = Task { [api] in
                // The server sends a keep-alive every 15 seconds, so a minute
                // of silence means the connection is gone.
                let events = api.events("\(runPath)/events?after=\(start)", body: [String: Any](), timeout: 60)
                for try await event in events {
                    self.apply(event, to: reply)
                }
            }
            reply.connection = connection
            var failure: Error?
            do {
                try await withTaskCancellationHandler {
                    try await connection.value
                } onCancel: {
                    connection.cancel()
                }
            } catch {
                failure = error
            }
            reply.connection = nil
            guard owns(reply), !Task.isCancelled else { break }
            if reply.hasReadToEnd { return nil }
            if reply.reconnectRequested { continue }
            if let failure, Self.isPermanent(failure) { return failure }
            if reply.cursor == start { reply.failures += 1 }

            // The stream ended early or dropped: ask where the run stands.
            do {
                if let fresh = ChatRunSnapshot(json: try await api.send("GET", runPath, timeout: 20)) {
                    reply.run = fresh
                    if reply.hasReadToEnd { return nil }
                }
            } catch {
                if Self.isPermanent(error) { return error }
                reply.failures = max(reply.failures, 1)
            }
            if reply.failures > 0 {
                await pause(Self.backoff(reply.failures), for: reply)
            }
        }
        return CancellationError()
    }

    /// Applies one event of the run's log. Events already applied are
    /// skipped, so a reconnect never repeats text.
    private func apply(_ event: ServerSentEvent, to reply: ReplyFollower) {
        guard owns(reply), let data = event.data.data(using: .utf8),
              let frame = try? JSONValue(data: data),
              let seq = frame["seq"].int, seq > reply.cursor else { return }
        reply.cursor = seq
        reply.failures = 0
        if frame["type"].string == "chunk" {
            reply.accumulator.consume(frame["payload"], at: Date(milliseconds: frame["createdAt"].double) ?? Date())
            publish(reply)
        } else if let run = ChatRunSnapshot(json: frame["run"]) {
            if reply.run == nil, !reply.startedHere { reply.catchUpSeq = run.lastEventSeq }
            reply.run = run
            publish(reply, force: reply.cursor >= reply.catchUpSeq)
        }
    }

    /// Mirrors a streaming reply to the screen, at most every 50 ms.
    func publish(_ reply: ReplyFollower, force: Bool = false) {
        guard replies[reply.assistantID] === reply, reply.cursor >= reply.catchUpSeq else { return }
        let now = Date()
        guard force || now.timeIntervalSince(reply.lastPublish) > 0.05 else {
            // Catch up after the burst, so the newest text is never left unshown.
            if !reply.publishScheduled {
                reply.publishScheduled = true
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(60))
                    reply.publishScheduled = false
                    self?.publish(reply, force: true)
                }
            }
            return
        }
        reply.lastPublish = now
        let shown = reply.accumulator.shown()
        guard reply.message.parts != shown.parts || reply.message.activity != reply.accumulator.activity
            || reply.message.liveTokensPerSecond != reply.accumulator.liveRate else { return }
        reply.message.parts = shown.parts
        reply.message.activity = reply.accumulator.activity
        reply.message.liveTokensPerSecond = reply.accumulator.liveRate
        if !shown.thinkingTimes.isEmpty {
            // Blocks of thinking that have ended show their time while the reply streams.
            var stats = reply.message.stats ?? GenerationStats()
            reply.accumulator.noteThinking(shown.thinkingTimes, in: &stats)
            reply.message.stats = stats
        }
        showUpdate(reply.message)
        if !reply.startedHere { recheckApprovals(in: reply) }
        allowRemembered(in: reply.message)
        noteWaitingApprovals(in: reply.message)
    }

    /// A reply picked up from the server can show approval requests that
    /// were answered already, or timed out; only those still waiting keep
    /// their Allow and Deny buttons.
    private func recheckApprovals(in reply: ReplyFollower) {
        for case .toolCall(let call) in reply.message.parts {
            guard let approvalID = call.approvalID, call.result == nil,
                  !decidedApprovals.contains(approvalID),
                  reply.checkedApprovals.insert(approvalID).inserted else { continue }
            Task {
                guard let json = try? await api.send(
                    "POST", "/api/inference/tool-approval-status",
                    body: ["approval_id": approvalID], timeout: 20
                ), json["pending"].bool == false else { return }
                decidedApprovals.insert(approvalID)
            }
        }
    }

    /// The reply as it ended, with how it ended.
    private func finalized(_ reply: ReplyFollower) -> ChatMessage {
        let accumulator = reply.accumulator
        let run = reply.run
        var finished = reply.message
        // A reply that could not be read keeps what is already shown.
        if reply.cursor > 0 { finished.parts = accumulator.parts(final: true) }
        finished.isStreaming = false
        finished.activity = nil
        finished.liveTokensPerSecond = nil
        finished.unsettledRunID = nil

        let timings = accumulator.timings
        var duration: Double?
        if let started = run?.startedAt, let ended = run?.completedAt { duration = ended.timeIntervalSince(started) }
        finished.stats = accumulator.stats(durationSeconds: duration, cancelled: run?.status == "cancelled")
        finished.serverTimings = timings.isNull ? nil : timings
        applyContextRecords(of: reply, to: &finished)

        switch run?.status {
        case "cancelled":
            finished.incompleteReason = "cancelled"
        case "failed":
            finished.incompleteReason = "interrupted"
            finished.errorText = replyFailureText(run?.error ?? "The reply stopped before it finished.")
        case "completed":
            finished.incompleteReason = accumulator.finishReason == "length" ? "length" : nil
        default:
            break
        }
        return finished
    }

    // MARK: Saving a run's reply

    /// Saves the final reply into the row its run owns. The server takes it
    /// only with the row's own parent, time and metadata, so those are read
    /// first and kept.
    private func settle(_ reply: ReplyFollower, finished: ChatMessage) async -> ChatMessage? {
        guard let run = reply.run else { return nil }
        let path = "/api/chat/threads/\(Self.pathComponent(reply.threadID))/messages/\(Self.pathComponent(reply.assistantID))"
        do {
            let stored = try await api.send("GET", path)
            let body = Self.settlePayload(finished: finished, stored: stored, run: run)
            try await api.send("PUT", path, body: body)
            var saved = finished
            saved.parentID = stored["parentId"].string
            if let createdAt = Date(milliseconds: stored["createdAt"].double) { saved.createdAt = createdAt }
            saved.incompleteReason = stored["metadata"]["incomplete"]["reason"].string
            return saved
        } catch APIError.server(409, _) {
            // Another device saved this reply first: show its copy. A row
            // still unsettled was only written to meanwhile, so this copy
            // stays and the next load of the chat saves it.
            guard let json = try? await api.send("GET", path), var saved = ChatMessage(json: json),
                  saved.unsettledRunID == nil else {
                reply.saveFailed = true
                return nil
            }
            saved.errorText = finished.errorText
            return saved
        } catch {
            reply.saveFailed = true
            if owns(reply) { report(error, prefix: "Couldn't save to chat history. ") }
            return nil
        }
    }

    /// The final reply in the shape the server accepts for a run's row:
    /// every stored metadata key is kept (including how the reply ended),
    /// and the row is marked settled at the run's last event.
    static func settlePayload(finished: ChatMessage, stored: JSONValue, run: ChatRunSnapshot) -> [String: Any] {
        var body = finished.storagePayload
        body["parentId"] = stored["parentId"].string ?? NSNull()
        if let createdAt = stored["createdAt"].double { body["createdAt"] = Int64(createdAt) }
        if stored["attachments"].isNull {
            body.removeValue(forKey: "attachments")
        } else {
            body["attachments"] = stored["attachments"].any
        }
        var metadata = stored["metadata"].object?.mapValues(\.any) ?? [:]
        let ours = body["metadata"] as? [String: Any] ?? [:]
        for (key, value) in ours where metadata[key] == nil && key != "incomplete" {
            metadata[key] = value
        }
        metadata["generationRunId"] = run.id
        metadata["generationSeq"] = run.lastEventSeq
        metadata["generationStatus"] = run.status
        metadata["generationSettled"] = true
        metadata["serverManaged"] = true
        body["metadata"] = metadata
        return body
    }

    // MARK: Notifications

    /// Posts the "reply finished" notification when the app is not in front.
    private func notifyIfAway(_ reply: ReplyFollower, finished: ChatMessage) {
        guard UIApplication.shared.applicationState != .active else { return }
        let title = threads.first { $0.id == reply.threadID }?.title ?? ChatThread.untitled
        let preview: String
        if let error = finished.errorText {
            preview = "The reply stopped: \(error)"
        } else {
            let text = finished.text.split(whereSeparator: \.isNewline).joined(separator: " ")
            preview = text.isEmpty ? "Reply finished." : text
        }
        notifications.replyFinished(threadID: reply.threadID, chatTitle: title, preview: preview)
    }

    // MARK: Background time

    /// Holds background time while replies are followed, so a reply that
    /// ends soon after the user leaves the app is still read and saved.
    /// iOS suspends the app after about half a minute regardless.
    func updateBackgroundWork() {
        if replies.isEmpty, settlingReplies.isEmpty {
            releaseBackgroundTask()
        } else if backgroundTask == .invalid, UIApplication.shared.applicationState != .background {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "chat-replies") { [weak self] in
                // Called on the main thread when background time runs out. The
                // task must be ended here, or iOS kills the app instead of
                // suspending it.
                MainActor.assumeIsolated {
                    self?.backgroundTimeRanOut()
                }
            }
        }
    }

    /// A live stream cannot be picked up again after suspension, so it is
    /// stopped and what arrived is saved. A server run keeps going on the
    /// server and is read again when the app returns.
    private func backgroundTimeRanOut() {
        for reply in replies.values where reply.isLive {
            reply.stopRequested = true
            reply.task?.cancel()
            postLiveCancel(reply.runID)
            // Nothing else will say that the reply was cut short.
            notifications.replyFinished(
                threadID: reply.threadID,
                chatTitle: threads.first { $0.id == reply.threadID }?.title ?? ChatThread.untitled,
                preview: "Paused when the app went to the background. Open the chat to continue."
            )
        }
        releaseBackgroundTask()
    }

    func releaseBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Retry helpers

    /// Waits before the next attempt. In the background it waits until the
    /// app is back, when `resumeReplies` cuts the wait short.
    private func pause(_ seconds: Double, for reply: ReplyFollower) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !Task.isCancelled, owns(reply) {
            if reply.reconnectRequested { return }
            if Date() >= deadline, UIApplication.shared.applicationState != .background { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Half a second, doubling up to eight, as in the web app.
    private static func backoff(_ failures: Int) -> Double {
        min(8, 0.5 * pow(2, Double(max(0, failures - 1))))
    }

    /// Errors that another attempt will not fix.
    private static func isPermanent(_ error: Error) -> Bool {
        switch error as? APIError {
        case .server(let status, _)?:
            return (400..<500).contains(status) && status != 408 && status != 429
        case .transport?, nil:
            return false
        default:
            return true
        }
    }
}
