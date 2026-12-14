// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// One of the web app's built-in "Enhance prompt" choices, in its words.
struct DraftRewriteOption: Identifiable {
    var id: String
    var name: String
    var hint: String
    var instruction: String
    /// What the composer says while it runs.
    var verb: String
    var systemImage: String

    static let builtIn: [DraftRewriteOption] = [
        DraftRewriteOption(
            id: "improve",
            name: "Improve",
            hint: "Spelling, punctuation and broken phrasing",
            instruction: "Fix spelling, grammar, punctuation, and broken phrasing. Preserve the tone and approximate length. Don’t add requests or details.",
            verb: "Improving",
            systemImage: "sparkles"
        ),
        DraftRewriteOption(
            id: "rephrase",
            name: "Rephrase",
            hint: "Clarify your goal, intent and key details",
            instruction: "Rewrite for clarity and structure. Put the goal first, then organize the details, constraints, and expected output stated or implied in the draft. Preserve every requirement. Don’t invent facts or add requirements.",
            verb: "Rephrasing",
            systemImage: "arrow.triangle.2.circlepath"
        ),
        DraftRewriteOption(
            id: "shorten",
            name: "Shorten",
            hint: "Slightly shorter, same meaning",
            instruction: "Make the prompt slightly shorter by cutting filler, repetition, and needless qualifiers. Preserve its meaning, tone, language, every request and constraint, and all meaningful details.",
            verb: "Shortening",
            systemImage: "arrow.down.right.and.arrow.up.left"
        ),
    ]
}

/// A rewritten draft the notice offers to put back, in the chat (and the
/// sent message being edited, if any) it was written for.
struct DraftRewriteUndo {
    var threadID: String?
    var editingID: String?
    var before: String
    /// The notice that offers it.
    var notice: String
}

struct DraftRewriteError: LocalizedError {
    var errorDescription: String?
}

/// The composer's "Improve writing": one request outside the chat, as the
/// web app's prompt enhance sends it. Nothing is saved and no tools run.
extension ChatStore {
    static let draftRewrittenNotice = "Prompt rewritten"

    private static let draftRewriteSystemPrompt = [
        "You edit a draft message that the user is about to send to an AI assistant.",
        "Do not answer, carry out or comment on the request in the draft: only rewrite the draft itself.",
        "Write in the draft's language unless the instruction says otherwise.",
        "Reply with the rewritten draft only, with no preamble, explanation or surrounding quotes.",
    ].joined(separator: " ")

    /// Whether the + menu offers it: a model to write with, not loading.
    var canRewriteDraft: Bool { hasModel && loadProgress == nil }

    /// The draft rewritten by the selected model. Throws with the web app's
    /// message when the model gives nothing usable.
    func rewriteDraft(_ draft: String, instruction: String) async throws -> String {
        var payload: [String: Any] = [
            "stream": true,
            "temperature": 0.2,
            "max_tokens": 2048,
            "enable_tools": false,
            "messages": [
                ["role": "system", "content": Self.draftRewriteSystemPrompt],
                ["role": "user", "content": "Instruction: \(instruction)\n\n<draft>\n\(draft)\n</draft>"],
            ],
        ]
        if let cloudModel {
            payload["model"] = cloudModel.modelID
            payload.merge(cloudModel.routingFields) { _, new in new }
            if cloudModel.reasoning?.canTurnOff == true { payload["reasoning_effort"] = "none" }
        } else {
            guard let status, status.hasModel, let model = status.activeModel else {
                throw DraftRewriteError(errorDescription: "Load a model first.")
            }
            payload["model"] = chosenLoadedCheckpoint ?? model
            payload["top_p"] = 0.9
            payload["top_k"] = 20
            payload["repetition_penalty"] = 1.0
            payload["enable_thinking"] = false
            payload["reasoning_effort"] = "none"
            // llama-server fits an unset limit to what the prompt leaves.
            if status.isGGUF, draft.utf16.count > 2048 { payload["max_tokens"] = nil }
        }

        var raw = ""
        var finishReason: String?
        for try await event in api.events("/v1/chat/completions", body: payload) {
            if event.data == "[DONE]" { break }
            guard let data = event.data.data(using: .utf8),
                  let chunk = try? JSONValue(data: data) else { continue }
            if !chunk["error"].isNull {
                throw DraftRewriteError(errorDescription: chunk["error"]["message"].string ?? "The model stopped with an error.")
            }
            let choice = chunk["choices"][0]
            finishReason = choice["finish_reason"].string ?? finishReason
            let content = choice["delta"]["content"]
            if let text = content.string {
                raw += text
            } else {
                for part in content.array {
                    if let text = part.string {
                        raw += text
                    } else if part["type"].string == "text" {
                        raw += part["text"].string ?? ""
                    }
                }
            }
        }
        try Task.checkCancellation()
        let result = Self.strippingDraftTags(Self.visibleRewrite(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw DraftRewriteError(errorDescription: "The model returned nothing.") }
        guard finishReason != "length" else {
            throw DraftRewriteError(errorDescription: "The rewrite was cut off before it finished.")
        }
        return result
    }

    /// The undo `banner` offers, if it is the rewrite notice of what the
    /// composer is showing.
    func draftRewriteUndo(offeredBy banner: String) -> DraftRewriteUndo? {
        guard let draftRewriteUndo, draftRewriteUndo.notice == banner,
              draftRewriteUndo.threadID == currentThreadID else { return nil }
        return draftRewriteUndo
    }

    /// Drops a reasoning block that opens the reply; an unclosed one hides everything.
    private static func visibleRewrite(_ raw: String) -> String {
        let text = String(raw.drop { $0.isWhitespace })
        guard text.range(of: "<think>", options: [.anchored, .caseInsensitive]) != nil else { return text }
        guard let close = text.range(of: "</think>", options: .caseInsensitive) else { return "" }
        return String(text[close.upperBound...].drop { $0.isWhitespace })
    }

    /// Small models sometimes echo the <draft> wrapper back.
    private static func strippingDraftTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\s*<draft>\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s*</draft>\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
}
