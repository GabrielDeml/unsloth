// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Where a shown message sits among its versions: "2 of 3".
struct VersionPosition: Equatable {
    var number: Int
    var count: Int
}

// Every version of the open chat is kept in `records`: edited questions and
// regenerated or continued replies are siblings under the same parent, as the
// web app stores them. `messages` is the path on screen, which ends at the
// chat's remembered branch end.

extension ChatStore {
    private static let rootKey = ""

    func clearVersions() {
        records = [:]
        unsavedReplyIDs = []
        shownChild = [:]
        keepsScrollPosition = false
        if !versionPositions.isEmpty { versionPositions = [:] }
    }

    // MARK: Showing a loaded chat

    /// Shows a freshly read history: the remembered branch (or `head`), with
    /// the live copies of replies this device follows. A reply started here
    /// whose question has not reached the server yet is kept with the turns
    /// it answers.
    func showStored(_ all: [ChatMessage], threadID: String, head: String? = nil) {
        var records: [String: ChatMessage] = [:]
        for message in all where records[message.id] == nil {
            records[message.id] = message
        }
        // A message whose save failed stays until it is saved again. One the
        // server lists did reach it (only the answer was lost): its copy wins,
        // so a later edit is not written over. A reply's copy saved while it
        // streamed is not its final one.
        for message in unsavedMessages.values where message.threadID == threadID {
            if records[message.id] == nil || partlySavedReplyIDs.contains(message.id) {
                records[message.id] = message
            } else {
                unsavedMessages[message.id] = nil
            }
        }
        for reply in Array(replies.values) + Array(settlingReplies.values) where reply.threadID == threadID {
            if records[reply.assistantID] == nil {
                guard reply.startedHere else { continue }
                for message in reply.history where records[message.id] == nil {
                    records[message.id] = message
                }
            }
            records[reply.assistantID] = reply.message
        }
        self.records = records
        let tree = MessageTree(Array(records.values))
        show(tree.openingHead(remembered: head ?? branchHeads.head(for: threadID)), in: tree)
    }

    /// Takes turns just added to the screen into the open chat's versions,
    /// and remembers the branch they extend.
    func adoptShownMessages() {
        // A reply that failed before writing anything was never saved, so
        // it is not a version once it leaves the screen.
        let shown = Set(messages.map(\.id))
        records = records.filter { id, _ in shown.contains(id) || !unsavedReplyIDs.contains(id) }
        for message in messages where records[message.id] == nil {
            records[message.id] = message
        }
        let tree = MessageTree(Array(records.values))
        remember(tree.path(to: messages.last?.id), in: tree)
        refreshVersions(tree)
    }

    /// Shows the branch that holds `messageID`, down to its newest turn.
    func showBranch(of messageID: String) {
        let tree = MessageTree(Array(records.values))
        guard tree.contains(messageID) else { return }
        show(tree.newestLeaf(under: messageID), in: tree)
    }

    /// A reply that was never saved is not on the server, so a chat that
    /// remembered it as its branch end reopens on `fallback` instead.
    func forgetUnsavedHead(_ replyID: String, threadID: String, fallback: String?) {
        if branchHeads.head(for: threadID) == replyID { branchHeads.set(fallback, for: threadID) }
    }

    /// Shows the branch that ends at `head` and updates the version pickers.
    private func show(_ head: String?, in tree: MessageTree) {
        let path = tree.path(to: head)
        remember(path, in: tree)
        let branch = path.compactMap { records[$0] }.filter { $0.role != .system }
        if branch != messages { messages = branch }
        refreshVersions(tree)
    }

    /// Remembers the branch on screen: as the chat's open branch, and as the
    /// version to return to below each of its messages.
    private func remember(_ path: [String], in tree: MessageTree) {
        for id in path {
            shownChild[tree.parent(of: id) ?? Self.rootKey] = id
        }
        if let currentThreadID { branchHeads.set(path.last, for: currentThreadID) }
    }

    /// Recounts the versions of the messages on screen.
    func refreshVersions(_ tree: MessageTree? = nil) {
        let tree = tree ?? MessageTree(Array(records.values))
        var positions: [String: VersionPosition] = [:]
        for message in messages {
            let versions = tree.versions(of: message.id)
            if versions.count > 1, let index = versions.firstIndex(of: message.id) {
                positions[message.id] = VersionPosition(number: index + 1, count: versions.count)
            }
        }
        if positions != versionPositions { versionPositions = positions }
    }

    // MARK: Switching versions

    /// Shows the previous (`step` -1) or next (+1) version of a message, with
    /// the turns that followed that version when it was last shown, else its
    /// first follow-ups, as the web app does.
    func showVersion(of messageID: String, step: Int) {
        guard !isGenerating else { return }
        let tree = MessageTree(Array(records.values))
        let versions = tree.versions(of: messageID)
        guard let index = versions.firstIndex(of: messageID), versions.indices.contains(index + step) else { return }
        var head = versions[index + step]
        shownChild[tree.parent(of: head) ?? Self.rootKey] = head
        var seen: Set<String> = [head]
        while true {
            let below = tree.children(of: head)
            guard let first = below.first else { break }
            let next = shownChild[head].flatMap { below.contains($0) ? $0 : nil } ?? first
            guard seen.insert(next).inserted else { break }
            head = next
        }
        let count = messages.count
        show(head, in: tree)
        if messages.count > count { keepsScrollPosition = true }
        Haptics.tap()
    }

    // MARK: Deleting a message

    /// Messages can be deleted once the chat is on the server and nothing is
    /// being written into it.
    var canDeleteMessages: Bool {
        guard let currentThreadID else { return false }
        return canSend && !unsyncedThreadIDs.contains(currentThreadID)
    }

    /// The ids a delete removes: the message, and for a question every reply
    /// to it, as in the web app. Later turns stay and move up to the parent.
    func idsRemovedByDeleting(_ message: ChatMessage) -> [String] {
        guard message.role == .user else { return [message.id] }
        let tree = MessageTree(Array(records.values))
        return [message.id] + tree.children(of: message.id).filter { records[$0]?.role == .assistant }
    }

    func deleteMessage(_ message: ChatMessage) async {
        guard canDeleteMessages, let threadID = currentThreadID,
              let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let removed = idsRemovedByDeleting(message)
        let gone = Set(removed)
        // The branch stays where it was unless its end goes; then it ends at
        // the nearest message before the deleted one.
        let shownEnd = messages.last?.id
        let head = shownEnd.flatMap { gone.contains($0) ? nil : $0 }
            ?? messages[..<index].last(where: { !gone.contains($0.id) })?.id
        let session = self.session
        do {
            // Only the named messages are deleted; the server moves the turns
            // below them up to the surviving parent.
            let json = try await api.send(
                "PUT", "/api/chat/threads/\(Self.pathComponent(threadID))/messages",
                body: ["messages": [Any](), "pruneMissing": true, "deletedMessageIds": removed]
            )
            guard session == self.session else { return }
            // Even with another chat open now, so it is not saved back.
            for id in removed { unsavedMessages[id] = nil }
            guard currentThreadID == threadID else { return }
            let all = json["messages"].array.compactMap(ChatMessage.init(json:))
            // A turn sent meanwhile keeps its own branch.
            showStored(all, threadID: threadID, head: messages.last?.id == shownEnd ? head : nil)
            Haptics.tap()
        } catch {
            guard session == self.session else { return }
            report(error, prefix: "Couldn't delete the message. ")
        }
    }

    // MARK: Model stamp

    /// The model that answers from now on, in the shape the web app records
    /// on each reply.
    var currentModelStamp: ModelStamp? {
        if let cloudModel {
            return ModelStamp(
                modelID: cloudModel.id,
                label: cloudModel.runsLlama ? cloudModel.title : cloudModel.modelID,
                providerType: cloudModel.providerType,
                providerName: cloudModel.providerName
            )
        }
        // The id the model is loaded by, which is what the web app records.
        // A model picked from several loaded is named by itself, not by a
        // status that may still describe the model before it.
        if let answering = answeringLoadedModel {
            return ModelStamp(modelID: answering.loadID, ggufVariant: answering.quant, label: activeModelTitle, providerType: "local")
        }
        guard let status, status.hasModel, let modelID = status.modelIdentifier ?? status.activeModel else { return nil }
        return ModelStamp(modelID: modelID, ggufVariant: status.ggufVariant, label: activeModelTitle, providerType: "local")
    }
}
