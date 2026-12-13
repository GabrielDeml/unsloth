// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation

/// Messages typed while a reply was being written, at most one per chat,
/// sent when that reply ends. They last for the session; a copy on disk
/// brings one that never went out back into its chat's field after a
/// relaunch.
@MainActor
@Observable
final class FollowUpQueue {
    enum State: Equatable {
        /// Waiting for the chat's reply to end.
        case waiting
        /// The reply ended normally. Goes out once the chat is open with
        /// that reply as its last message.
        case due(after: String)
        /// The reply did not end normally; goes back into the chat's field.
        case returned
    }

    struct Entry: Equatable {
        var text: String
        var state: State
    }

    private static let defaultsKey = "chat.queuedFollowUps"

    /// By chat id.
    private(set) var entries: [String: Entry] { didSet { save() } }

    init() {
        // Left by an earlier launch: nothing is waiting for those replies now.
        let saved = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        entries = saved.mapValues { Entry(text: $0, state: .returned) }
    }

    func queue(_ text: String, threadID: String) {
        entries[threadID] = Entry(text: text, state: .waiting)
    }

    func mark(_ threadID: String, _ state: State) {
        entries[threadID]?.state = state
    }

    func take(_ threadID: String) -> String? {
        entries.removeValue(forKey: threadID)?.text
    }

    func takeAll() -> [String: String] {
        defer { entries = [:] }
        return entries.mapValues(\.text)
    }

    /// A follow-up put back goes in front of what the field holds, since it
    /// was written first.
    nonisolated static func merge(_ followUp: String, into field: String) -> String {
        guard !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return followUp }
        return followUp + "\n\n" + field
    }

    private func save() {
        let texts = entries.mapValues(\.text)
        if texts.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        } else {
            UserDefaults.standard.set(texts, forKey: Self.defaultsKey)
        }
    }
}

/// What the open chat's follow-up needs from the composer now.
enum FollowUpStep: Equatable {
    case send(threadID: String)
    case putBack(threadID: String)
}

extension ChatStore {
    // MARK: Queueing

    /// The open chat's follow-up until it goes out or back into the field.
    var queuedFollowUp: String? {
        guard let currentThreadID, let entry = followUps.entries[currentThreadID],
              entry.state != .returned else { return nil }
        return entry.text
    }

    /// A follow-up can be queued while the open chat writes a reply and has
    /// none queued yet.
    var canQueueFollowUp: Bool {
        guard isGenerating, let currentThreadID else { return false }
        return followUps.entries[currentThreadID] == nil
    }

    /// Returns whether the text was queued, so the composer clears its field.
    @discardableResult
    func queueFollowUp(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canQueueFollowUp, let currentThreadID, !trimmed.isEmpty else { return false }
        followUps.queue(trimmed, threadID: currentThreadID)
        return true
    }

    func discardFollowUp() {
        guard let currentThreadID else { return }
        _ = followUps.take(currentThreadID)
    }

    /// Puts the open chat's follow-up in front of its draft, which the
    /// composer then reads back into the field.
    func returnFollowUp() {
        guard let currentThreadID, let text = followUps.take(currentThreadID) else { return }
        drafts.set(FollowUpQueue.merge(text, into: drafts.text(for: currentThreadID)), for: currentThreadID)
    }

    // MARK: Sending

    /// A due follow-up goes out only once the chat is loaded and idle with
    /// the reply it waited for as its last message; with anything else last
    /// it goes back into the field instead.
    var followUpStep: FollowUpStep? {
        guard let currentThreadID, let entry = followUps.entries[currentThreadID] else { return nil }
        switch entry.state {
        case .waiting:
            return nil
        case .returned:
            return .putBack(threadID: currentThreadID)
        case .due(let after):
            guard canSend, let last = messages.last else { return nil }
            // A chat gone from the list would be sent to as a new chat.
            guard last.id == after, currentThread != nil else { return .putBack(threadID: currentThreadID) }
            return .send(threadID: currentThreadID)
        }
    }

    /// Sends the open chat's follow-up through the normal send path. Returns
    /// false when it could not go out and was put back into the draft.
    @discardableResult
    func sendFollowUp() -> Bool {
        guard let currentThreadID, let text = followUps.take(currentThreadID) else { return true }
        // Sending clears the chat's draft, which is the text still in the field.
        let draft = drafts.text(for: currentThreadID)
        guard send(text: text) else {
            drafts.set(FollowUpQueue.merge(text, into: draft), for: currentThreadID)
            return false
        }
        drafts.set(draft, for: currentThreadID)
        return true
    }

    // MARK: Reply ends

    /// Called as each reply ends. Its chat's follow-up becomes due after a
    /// reply that ended normally, once no other reply runs in the chat, and
    /// goes back into the field after one that failed, was stopped or had a
    /// tool call denied.
    func followUpAfterReply(_ reply: ReplyFollower) {
        // One already due keeps the reply it was queued behind.
        guard let entry = followUps.entries[reply.threadID], entry.state == .waiting else { return }
        if !Self.endedNormally(reply) {
            followUps.mark(reply.threadID, .returned)
        } else if !replies.values.contains(where: { $0.threadID == reply.threadID }) {
            followUps.mark(reply.threadID, .due(after: reply.assistantID))
        }
    }

    /// On sign-out or a server change every follow-up goes back into its
    /// chat's draft.
    func returnAllFollowUps() {
        for (threadID, text) in followUps.takeAll() {
            drafts.set(FollowUpQueue.merge(text, into: drafts.text(for: threadID)), for: threadID)
        }
    }

    private static func endedNormally(_ reply: ReplyFollower) -> Bool {
        let message = reply.message
        guard !reply.stopRequested, !reply.saveFailed, !message.isStreaming, message.errorText == nil,
              message.incompleteReason != "cancelled", message.incompleteReason != "interrupted" else { return false }
        if let run = reply.run {
            guard run.status == "completed" else { return false }
        } else if !reply.isLive {
            // Never reached the server.
            return false
        }
        return !message.parts.contains { part in
            if case .toolCall(let call) = part { return call.outcome == .declined }
            return false
        }
    }
}
