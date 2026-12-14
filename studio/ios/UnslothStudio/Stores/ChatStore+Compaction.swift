// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// "Compact now", as the web app's chat menu and /compact ask for it: the
/// chat is marked, and its next reply goes out asking the server to start a
/// fresh context (a local model) or to summarize the older turns (a cloud
/// connection). Kept for this session only; what the server compacted is
/// recorded with the reply, as an automatic compaction is.
@MainActor
@Observable
final class CompactionRequests {
    /// Chats whose next reply compacts.
    var requested = Set<String>()
    /// The reply that took each chat's request, by chat, so its request
    /// still carries the fields when it is built again before it goes out.
    @ObservationIgnored var takenBy: [String: String] = [:]

    func forget(_ threadID: String) {
        requested.remove(threadID)
        takenBy[threadID] = nil
    }

    func reset() {
        requested = []
        takenBy = [:]
    }
}

extension ChatStore {
    /// The request field an older server's chat runs refuse; once refused,
    /// the item is not offered again on that server.
    private static let compactField = "compact_context"

    /// Whether the open chat's menu offers "Compact now", as the web app
    /// does: a chat with messages that the phone can send into, and a cloud
    /// connection or a local GGUF, MLX or NPU model with tool support.
    func offersCompaction(_ thread: ChatThread) -> Bool {
        guard thread.id == currentThreadID, thread.pairID == nil, !messages.isEmpty,
              !openChatIsCharacterChat, !runFieldsRefused.contains(Self.compactField) else { return false }
        if let cloudModel {
            // "Drop oldest turns" only drops turns once the chat is full, so
            // there is nothing to do on demand for such a connection.
            let connection = connections.first { $0.id == cloudModel.providerID }
            return !cloudModel.isOnDevice && connection?.compactionMode != "rolling"
        }
        guard let status, status.hasModel, status.supportsTools else { return false }
        return status.isGGUF || status.isMLX || status.isNPU
    }

    /// Not while a reply runs or a model loads, here or on another device.
    func canCompact(_ thread: ChatThread) -> Bool {
        canSend && !replyingThreadIDs.contains(thread.id) && !compaction.requested.contains(thread.id)
    }

    /// The open chat waits to compact with its next message.
    var openChatCompactionPending: Bool {
        guard let currentThreadID, !isGenerating, cloudModel?.isOnDevice != true else { return false }
        return compaction.requested.contains(currentThreadID)
    }

    /// Returns whether the chat was marked.
    @discardableResult
    func requestCompaction(of thread: ChatThread) -> Bool {
        guard offersCompaction(thread), canCompact(thread) else { return false }
        compaction.requested.insert(thread.id)
        return true
    }

    func cancelCompaction(of threadID: String) {
        compaction.requested.remove(threadID)
    }

    /// Adds the web app's compaction request fields to a reply's request.
    /// The first request built for a chat after it was marked takes the
    /// mark, so it clears once the message goes out, compacted or not; a
    /// rebuild of that same request (same run id) keeps the fields. An
    /// older server that refuses the field gets the message without it.
    func applyCompactionRequest(to payload: inout [String: Any], runID: String, threadID: String) {
        // A model on this device does not compact: a mark made with another model waits for it.
        guard cloudModel?.isOnDevice != true else { return }
        // Checked first: removing a chat that is not there still counts as a
        // change, and redraws every view that reads the compaction state.
        if compaction.requested.contains(threadID) {
            compaction.requested.remove(threadID)
            compaction.takenBy[threadID] = runID
        }
        guard compaction.takenBy[threadID] == runID, !runFieldsRefused.contains(Self.compactField) else { return }
        if let cloudModel {
            // Asked for by the user, so it applies with Auto-compact off too.
            if let connection = connections.first(where: { $0.id == cloudModel.providerID }) {
                payload.merge(connection.compactionFields(for: cloudModel.modelID, autoCompact: true)) { _, new in new }
            }
        } else {
            guard let status, status.isGGUF || status.isMLX || status.isNPU else { return }
        }
        // The server compacts only a request that may shorten the chat.
        payload["context_overflow"] = "truncate_oldest"
        payload[Self.compactField] = true
    }
}
