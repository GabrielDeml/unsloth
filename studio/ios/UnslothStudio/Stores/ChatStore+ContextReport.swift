// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// What fills the loaded model's context for the open chat, counted by the
/// server (`breakdown` of `/api/inference/chat/count_tokens`), read as the
/// web app's context panel reads it (`deriveContextView`).
struct ContextBreakdown: Equatable {
    var used: Int
    var window: Int
    /// The system prompt, saved memory included.
    var system: Int
    /// Tool schemas, skills and MCP tools included.
    var tools: Int
    var toolCount: Int
    var messages: Int
    /// Where the chat compacts automatically.
    var compactAt: Int?

    init?(json: JSONValue, fallbackWindow: Int?) {
        let parts = json["breakdown"]
        guard let window = json["context_length"].int.flatMap({ $0 > 0 ? $0 : nil }) ?? fallbackWindow, window > 0,
              let used = json["input_tokens"].int, let system = parts["system"].int,
              let tools = parts["tools"].int, let messages = parts["messages"].int else { return nil }
        self.used = used
        self.window = window
        self.system = system
        self.tools = tools
        toolCount = parts["tool_names"].stringArray.count
        self.messages = messages
        compactAt = json["compaction_budget"].int.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Kept for the reply past the compaction point; `nil` without one.
    var reserved: Int? {
        guard let compactAt, compactAt < window else { return nil }
        return min(max(0, window - used), window - compactAt)
    }

    var free: Int { max(0, window - used) - (reserved ?? 0) }
}

extension ChatStore {
    /// The last reply's token counts behind the context indicator.
    var openChatLastContextUsage: ContextUsage? {
        guard openChatContextUsage != nil else { return nil }
        return messages.last(where: { $0.role == .assistant && $0.contextUsage != nil })?.contextUsage
    }

    /// Why the open chat's context is not counted by part now, as the web
    /// app's panel says it, empty when there is nothing to say; `nil` when
    /// it can be counted.
    var contextBreakdownUnavailable: String? {
        if let cloudModel {
            return cloudModel.isOnDevice
                ? "\(cloudModel.title) reports only a total, so there is no breakdown."
                : "API models report only a total, so there is no breakdown."
        }
        guard let thread = currentThread, status?.hasModel == true, statusDescribesAnsweringModel,
              loadProgress == nil, !messages.isEmpty else { return "" }
        // The server counts only while no reply is being written.
        if !replyingThreadIDs.isEmpty { return "Wait for the current response to finish." }
        // Declined as the web app declines them: the server would refuse or miscount.
        if messages.contains(where: { !$0.imageSources.isEmpty }) {
            return "Cannot count tokens for messages containing images."
        }
        if messages.contains(where: { !$0.audioClips.isEmpty }) {
            return "Cannot count tokens for messages containing audio."
        }
        if messages.last(where: { $0.role == .user })?.videoClips.isEmpty == false || videoReplay(in: messages) != nil {
            return "Cannot count tokens for messages containing video."
        }
        if status?.isGGUF != true, messages.contains(where: { $0.contextTruncation != nil }) {
            return "Cannot count tokens for a compacted chat on this model."
        }
        // Building the request would take the chat's compaction request.
        if compaction.requested.contains(thread.id) { return "This chat compacts with your next message." }
        return nil
    }

    /// Counts the open chat's prompt by part with the loaded model, from the
    /// request its next reply would send. `nil` from a server that does not
    /// count by part.
    func countOpenChatContext() async throws -> ContextBreakdown? {
        guard contextBreakdownUnavailable == nil, let thread = currentThread, let status else { return nil }
        var payload = completionPayload(history: messages, cancelID: UUID().uuidString.lowercased(), threadID: thread.id)
        for field in ["stream", "stream_options", "cancel_id"] { payload[field] = nil }
        payload["breakdown"] = true
        let json: JSONValue
        do {
            json = try await api.send("POST", "/api/inference/chat/count_tokens", body: payload, timeout: 60)
        } catch APIError.server(let code, _) where code == 404 || code == 405 {
            return nil
        }
        // Counted by whatever model is loaded, which may have changed.
        if let counted = json["model"].string {
            let asked = [payload["model"] as? String, status.modelIdentifier, status.activeModel, answeringLoadedModel?.loadID]
            guard asked.compactMap({ $0 }).contains(where: { Self.sameModel($0, counted) }) else {
                throw ContextCountError.modelChanged
            }
        }
        return ContextBreakdown(json: json, fallbackWindow: status.contextLength)
    }
}

enum ContextCountError: LocalizedError {
    case modelChanged

    var errorDescription: String? { "The loaded model changed while counting. Try again." }
}
