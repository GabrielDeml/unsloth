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
        /// The reply was stopped so this goes out next, as the web app's
        /// Steer does: sent once the chat is idle, however the reply ended.
        case steering
    }

    struct Entry: Equatable {
        var text: String
        /// Photos and read documents queued with the text. Kept in memory
        /// only, like the composer's.
        var images: [PendingImage] = []
        var documents: [PendingDocument] = []
        var state: State

        /// The text, then the names of what goes with it, as the web app
        /// lists a queued message.
        var summary: String {
            let names = images.map(\.name) + documents.map(\.name)
            return ([text.split(whereSeparator: \.isNewline).joined(separator: " ")] + names)
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        }
    }

    private static let defaultsKey = "chat.queuedFollowUps"

    /// By chat id.
    private(set) var entries: [String: Entry] { didSet { save() } }

    /// The account's follow-up behavior (`chat.followUpBehavior` in the web
    /// app's preferences): a message sent during a reply steers it instead
    /// of waiting for it.
    var steers = false

    init() {
        // Left by an earlier launch: nothing is waiting for those replies now.
        let saved = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        entries = saved.mapValues { Entry(text: $0, state: .returned) }
    }

    func queue(_ text: String, images: [PendingImage], documents: [PendingDocument], threadID: String) {
        entries[threadID] = Entry(text: text, images: images, documents: documents, state: .waiting)
    }

    func mark(_ threadID: String, _ state: State) {
        entries[threadID]?.state = state
    }

    func take(_ threadID: String) -> Entry? {
        entries.removeValue(forKey: threadID)
    }

    func takeAll() -> [String: String] {
        defer { entries = [:] }
        return entries.mapValues(\.text)
    }

    /// A follow-up put back goes in front of what the field holds, since it
    /// was written first.
    nonisolated static func merge(_ followUp: String, into field: String) -> String {
        guard !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return followUp }
        guard !followUp.isEmpty else { return field }
        return followUp + "\n\n" + field
    }

    private func save() {
        let texts = entries.compactMapValues { $0.text.isEmpty ? nil : $0.text }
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
    var queuedFollowUp: FollowUpQueue.Entry? {
        guard let currentThreadID, let entry = followUps.entries[currentThreadID],
              entry.state != .returned else { return nil }
        return entry
    }

    /// A follow-up can be queued while the open chat writes a reply and has
    /// none queued yet.
    var canQueueFollowUp: Bool {
        guard isGenerating, let currentThreadID else { return false }
        return followUps.entries[currentThreadID] == nil
    }

    /// Returns whether the message was queued, so the composer clears its
    /// field and attachments.
    @discardableResult
    func queueFollowUp(_ text: String, images: [PendingImage] = [], documents: [PendingDocument] = []) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canQueueFollowUp, let currentThreadID,
              !(trimmed.isEmpty && images.isEmpty && documents.isEmpty) else { return false }
        followUps.queue(trimmed, images: images, documents: documents, threadID: currentThreadID)
        if followUps.steers { steerFollowUp() }
        return true
    }

    /// The open chat's queued follow-up can still steer its running reply.
    var canSteerFollowUp: Bool {
        guard isGenerating, let currentThreadID else { return false }
        return followUps.entries[currentThreadID]?.state == .waiting
    }

    /// Stops the open chat's reply and sends its queued follow-up next.
    func steerFollowUp() {
        guard canSteerFollowUp, let currentThreadID else { return }
        followUps.mark(currentThreadID, .steering)
        stop()
    }

    func discardFollowUp() {
        guard let currentThreadID else { return }
        _ = followUps.take(currentThreadID)
    }

    /// Puts the open chat's follow-up in front of its draft, which the
    /// composer then reads back into the field. Returns the follow-up, whose
    /// attachments the composer puts back.
    @discardableResult
    func returnFollowUp() -> FollowUpQueue.Entry? {
        guard let currentThreadID, let entry = followUps.take(currentThreadID) else { return nil }
        drafts.set(FollowUpQueue.merge(entry.text, into: drafts.text(for: currentThreadID)), for: currentThreadID)
        return entry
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
        case .steering:
            // Not before the stopped reply's final save, which the next turn follows.
            guard canSend, !settlingReplies.values.contains(where: { $0.threadID == currentThreadID }) else { return nil }
            guard currentThread != nil else { return .putBack(threadID: currentThreadID) }
            return .send(threadID: currentThreadID)
        }
    }

    /// Sends the open chat's follow-up through the normal send path. One
    /// that cannot go out is marked to go back into the field, attachments
    /// and all.
    func sendFollowUp() {
        guard let currentThreadID, let entry = followUps.entries[currentThreadID] else { return }
        // Sending clears the chat's draft, which is the text still in the field.
        let draft = drafts.text(for: currentThreadID)
        guard entry.images.isEmpty || canAttachImages,
              send(text: entry.text, images: entry.images, documents: entry.documents.compactMap(\.attachment)) else {
            followUps.mark(currentThreadID, .returned)
            return
        }
        _ = followUps.take(currentThreadID)
        drafts.set(draft, for: currentThreadID)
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

    /// On sign-out or a server change every follow-up's text goes back into
    /// its chat's draft, and follow-ups queue until the next account's
    /// preference is read.
    func returnAllFollowUps() {
        followUps.steers = false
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
