// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

// Continue resumes a reply that stopped early, or extends a finished one
// ("Continue response"), the way the web app does: the conversation goes out
// again with the partial reply as the last assistant turn and
// `continue_final_message`, so the model picks up mid-sentence. The
// result is a new version of the reply (a sibling under the same question)
// holding the partial plus the new text, so the original stays reachable.
// Like the web app, it runs on the live stream, never as a server run.

/// The partial reply a continuation starts from, and how its new text joins it.
struct ContinuationSeed {
    /// The stopped reply, shown again when the continuation adds nothing.
    var partialID: String
    var text: String
    /// Providers that ignore the prefill can restate its last words or start
    /// over; local models resume at the exact token and are joined as is.
    var repairs: Bool

    /// A shared boundary shorter than this is likely coincidence.
    private static let minOverlap = 12
    private static let maxOverlap = 400
    private static let restartProbe = 48

    /// The finished reply's parts, with the continuation joined to the partial.
    func merged(_ parts: [MessagePart]) -> [MessagePart] {
        guard repairs, let index = parts.firstIndex(where: {
            if case .text(let value) = $0 { return value.hasPrefix(text) } else { return false }
        }), case .text(let value) = parts[index] else { return parts }
        var parts = parts
        let rest = String(value.dropFirst(text.count))
        // Thinking before the new text leaves that text in a part of its own.
        guard rest.isEmpty, let next = parts[(index + 1)...].firstIndex(where: {
            if case .reasoning = $0 { return false } else { return true }
        }), case .text(let continuation) = parts[next] else {
            parts[index] = .text(Self.join(text, rest))
            return parts
        }
        let joined = Self.join(text, continuation)
        if joined.hasPrefix(text) {
            let added = String(joined.dropFirst(text.count))
            if added.isEmpty { parts.remove(at: next) } else { parts[next] = .text(added) }
        } else {
            // The model started over.
            parts.remove(at: index)
        }
        return parts
    }

    /// The web app's join: a model that started over replaces the partial;
    /// otherwise a repeated stretch at the seam is dropped once.
    static func join(_ partial: String, _ continuation: String) -> String {
        guard !partial.isEmpty, !continuation.isEmpty else { return partial + continuation }
        let head = partial.drop(while: \.isWhitespace).prefix(restartProbe)
        if head.count >= restartProbe, continuation.drop(while: \.isWhitespace).hasPrefix(head) {
            return continuation
        }
        let limit = min(partial.count, continuation.count, maxOverlap)
        if limit >= minOverlap {
            for size in stride(from: limit, through: minOverlap, by: -1)
            where continuation.hasPrefix(partial.suffix(size)) {
                return partial + continuation.dropFirst(size)
            }
        }
        return partial + continuation
    }
}

extension ChatStore {
    /// Why a reply ended that Continue can resume.
    static let resumableReasons: Set<String> = ["length", "cancelled", "interrupted"]

    /// Providers that refuse a conversation ending in an assistant turn get
    /// an instruction instead.
    private static let prefillRejectingProviders: Set<String> = [
        "anthropic", "gemini", "mistral", "github_copilot", OnDeviceModels.providerType,
    ]
    private static let exactResumeProviders: Set<String> = ["vllm", "llama_cpp", "unsloth_studio"]
    private static let continueInstruction =
        "Continue your previous response from exactly where it stopped. "
        + "Do not repeat any text you already wrote and do not restate the answer."

    /// The model in use is sent the partial reply as an instruction instead.
    /// A downloaded model on this device writes on in the reply itself.
    private var rejectsPrefill: Bool {
        guard let cloudModel, !cloudModel.runsLlama else { return false }
        return Self.prefillRejectingProviders.contains(cloudModel.providerType)
    }

    /// The model in use resumes at the exact token, so its text is joined as is.
    private var resumesExactly: Bool {
        guard let cloudModel else { return true }
        return cloudModel.runsLlama || Self.exactResumeProviders.contains(cloudModel.providerType)
    }

    /// The answer text a reply can be resumed from: replies with tool calls,
    /// images or files cannot be, since the resumed turn would lack them.
    /// `finished` asks about a reply that ended on its own, which the web
    /// app's "Continue response" also extends, unless it cites sources: the
    /// new version would restart their numbering.
    static func continuationText(of message: ChatMessage, finished: Bool = false) -> String? {
        guard message.role == .assistant else { return nil }
        if finished {
            guard message.incompleteReason == nil, message.errorText == nil, message.researchRunID == nil,
                  message.sources.isEmpty else { return nil }
        } else {
            guard let reason = message.incompleteReason, resumableReasons.contains(reason) else { return nil }
        }
        var text = ""
        for part in message.parts {
            switch part {
            case .text(let value): text += value
            case .reasoning: continue
            default: return nil
            }
        }
        // A spoken reply holds its audio in the text; the web app does not
        // continue those either.
        guard AudioPlayerTag.pieces(of: text) == nil else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// Resumes the last reply on screen as a new version of it.
    func continueReply(_ partial: ChatMessage) {
        guard canSend, hasModel, let thread = currentThread, !partial.isStreaming,
              let text = Self.continuationText(of: partial) ?? Self.continuationText(of: partial, finished: true),
              messages.last?.id == partial.id, messages.count >= 2,
              messages[messages.count - 2].role == .user, !refusesImages(in: messages) else { return }
        messages.removeLast()
        let history = messages

        var reply = ChatMessage(
            threadID: thread.id, parentID: history.last?.id, role: .assistant, parts: [.text(text)],
            createdAt: Self.stamp(after: partial)
        )
        reply.isStreaming = true
        reply.modelStamp = currentModelStamp
        messages.append(reply)
        streamTick += 1
        adoptShownMessages()

        let runID = UUID().uuidString.lowercased()
        let follower = ReplyFollower(
            threadID: thread.id, runID: runID, message: reply, history: history, startedHere: true
        )
        // The new text streams onto the partial.
        follower.accumulator.consume(.object([
            "choices": .array([.object(["delta": .object(["content": .string(text)])])]),
        ]))
        follower.continuation = ContinuationSeed(partialID: partial.id, text: text, repairs: !resumesExactly)
        follower.isLive = true

        let request = ReplyRequest(
            thread: thread, unsavedUserMessage: nil, userMessageID: history.last?.id ?? "",
            payload: continuationPayload(history: history, text: text, runID: runID, threadID: thread.id),
            carriesImages: false, firstQuestion: history.first { $0.role == .user }?.text
        )
        let record = modelRecord
        register(follower)
        follower.task = Task { [weak self] in
            guard let self else { return }
            var request = request
            // A model just picked from those loaded: built again once its
            // status is read, unless another model was selected meanwhile.
            if !self.statusDescribesAnsweringModel {
                await self.readAnsweringModelStatus()
                if self.modelRecord?.id == record?.id, self.modelRecord?.variant == record?.variant {
                    request.payload = self.continuationPayload(history: history, text: text, runID: runID, threadID: thread.id)
                }
            }
            await self.streamLive(follower, request: request)
        }
    }

    /// The request that resumes `text` as the last assistant turn.
    private func continuationPayload(history: [ChatMessage], text: String, runID: String, threadID: String) -> [String: Any] {
        var payload = completionPayload(history: history, cancelID: runID, threadID: threadID)
        var outbound = payload["messages"] as? [[String: Any]] ?? []
        outbound.append(["role": "assistant", "content": text])
        if rejectsPrefill {
            outbound.append(["role": "user", "content": Self.continueInstruction])
        }
        payload["messages"] = outbound
        payload["continue_final_message"] = true
        return payload
    }
}
