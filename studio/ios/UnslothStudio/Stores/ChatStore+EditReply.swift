// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A reply opened for editing: the stored record, and its text as the web
/// app's "Edit response" puts it in the editor.
struct ReplyEdit {
    var stored: JSONValue
    var text: String
}

extension ChatStore {
    /// Where the web app offers "Edit response": every saved reply that is
    /// not a Deep Research report. An archived chat is only read.
    func canEditReply(_ message: ChatMessage) -> Bool {
        message.role == .assistant && message.researchRunID == nil && !unsavedReplyIDs.contains(message.id)
            && !openChatIsArchived
    }

    /// Edits wait while the chat is writing a reply or saving one.
    func replyEditIsBlocked(_ message: ChatMessage) -> Bool {
        replyingThreadIDs.contains(message.threadID) || settlingReplies[message.id] != nil
    }

    /// Reads the reply as the server stores it, so parts and metadata the
    /// phone does not model survive the edit.
    func replyEdit(for message: ChatMessage) async throws -> ReplyEdit {
        let stored = try await api.send("GET", Self.messagePath(message))
        return ReplyEdit(stored: stored, text: ReplyEditText.tagged(stored["content"]))
    }

    /// Saves the edited text as the web app does (update-thread-message.ts):
    /// text and thinking come from the editor, cards stay where their markers
    /// are, the server's run links are dropped and the revision goes up.
    /// The saved reply replaces the one on screen, so the next turn sends it.
    func saveReplyEdit(_ edit: ReplyEdit, text: String, of message: ChatMessage) async throws {
        guard text != edit.text else { return }
        let previous = edit.stored["content"]
        let content = ReplyEditText.merge(text, into: previous)
        let unchanged = ReplyEditText.tagged(.array(content)) == edit.text
            && ReplyEditText.cards(in: .array(content)) == ReplyEditText.cards(in: previous)

        var metadata = edit.stored["metadata"].object ?? [:]
        for key in Self.serverOwnedMetadataKeys { metadata.removeValue(forKey: key) }
        if !unchanged {
            let revision = metadata["revision"]?.double.flatMap { $0 > 0 && $0.rounded() == $0 ? Int($0) : nil } ?? 0
            metadata["revision"] = .number(Double(revision + 1))
        }

        var body: [String: Any] = [
            "id": message.id,
            "threadId": message.threadID,
            "parentId": edit.stored["parentId"].string ?? NSNull(),
            "role": edit.stored["role"].string ?? "assistant",
            "content": content.map(\.any),
            "createdAt": edit.stored["createdAt"].any,
        ]
        if !edit.stored["attachments"].isNull { body["attachments"] = edit.stored["attachments"].any }
        if !metadata.isEmpty { body["metadata"] = JSONValue.object(metadata).any }

        let saved = try await api.send(
            "PUT", Self.messagePath(message),
            query: [URLQueryItem(name: "allowGenerationEdit", value: "true")],
            body: body
        )
        // A copy kept from a save whose answer was lost must not undo the edit.
        unsavedMessages[message.id] = nil
        guard var updated = ChatMessage(json: saved) ?? ChatMessage(json: JSONValue(any: body)) else { return }
        updated.errorText = message.errorText
        // This device made the change, so the open chat is not read back.
        replyChanges[message.threadID, default: 0] += 1
        showUpdate(updated)
    }

    private static func messagePath(_ message: ChatMessage) -> String {
        "/api/chat/threads/\(pathComponent(message.threadID))/messages/\(pathComponent(message.id))"
    }

    /// The web app's server-owned keys (studio_db._SERVER_MANAGED_LINK_KEYS),
    /// and the Gemini replay an edited reply no longer matches.
    private static let serverOwnedMetadataKeys = [
        "researchRunId", "researchRun", "researchStatus", "researchPlanRevision", "serverManaged",
        "generationRunId", "generationSeq", "generationStatus", "generationSettled",
        "geminiContinuationReplay",
    ]
}

/// The web app's editable form of a reply (update-thread-message.ts): text
/// as is, thinking inside `<THINK>` tags, and a numbered `<TOOL n: name>`
/// marker where each other part sat.
enum ReplyEditText {
    static func tagged(_ content: JSONValue) -> String {
        if let text = content.string { return escape(text) }
        guard case .array(let parts) = content else { return "" }
        var slot = 0
        return parts.compactMap { part -> String? in
            if let text = part.string { return escape(text) }
            guard isTruthy(part) else { return nil }
            guard isEditable(part) else {
                slot += 1
                return "<TOOL \(slot): \(label(of: part))>"
            }
            guard let text = rawText(of: part).string, !text.isEmpty else { return nil }
            if part["type"].string == "reasoning" {
                return "<THINK>\n\(escape(text.trimmingCharacters(in: .whitespacesAndNewlines)))\n</THINK>"
            }
            return escape(text)
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    /// The parts the editor cannot change: cards, images, sources.
    static func cards(in content: JSONValue) -> [JSONValue] {
        content.array.filter { isTruthy($0) && !isEditable($0) }
    }

    /// The reply's new content: edited text merged into as few text parts as
    /// the markers allow, each card back at its marker, and cards whose
    /// marker was deleted at the end.
    static func merge(_ text: String, into previous: JSONValue) -> [JSONValue] {
        var content: [JSONValue] = []
        var ownText = Set<Int>()
        func pushText(_ text: String) {
            if let last = content.indices.last, ownText.contains(last), let earlier = content[last]["text"].string {
                content[last] = .object(["type": .string("text"), "text": .string(earlier + "\n\n" + text)])
                return
            }
            content.append(.object(["type": .string("text"), "text": .string(text)]))
            ownText.insert(content.count - 1)
        }

        let cards = cards(in: previous)
        var restored = Set<Int>()
        for part in parse(text) {
            switch part {
            case .text(let text):
                pushText(text)
            case .reasoning(let text):
                content.append(.object(["type": .string("reasoning"), "text": .string(text)]))
            case .tool(let slot, let marker):
                let index = slot - 1
                if cards.indices.contains(index), !restored.contains(index) {
                    restored.insert(index)
                    content.append(cards[index])
                } else {
                    pushText(marker)
                }
            }
        }
        for (index, card) in cards.enumerated() where !restored.contains(index) {
            content.append(card)
        }
        return content
    }

    private enum Part {
        case text(String)
        case reasoning(String)
        case tool(slot: Int, marker: String)
    }

    private static func parse(_ text: String) -> [Part] {
        var parts: [Part] = []
        var reading = false
        var sawTag = false
        var last = text.startIndex
        func add(_ range: Range<String.Index>, beforeTag: Bool) {
            let kept = stripSeparators(String(text.unicodeScalars[range]), afterTag: sawTag, beforeTag: beforeTag)
            guard !kept.isEmpty else { return }
            parts.append(reading ? .reasoning(unescape(kept)) : .text(unescape(kept)))
        }
        // The slot number keeps prose and half-deleted markers from matching.
        let tag = #/<\/?THINK>|<TOOL ([0-9]+): [^<>\r\n]*>/#.matchingSemantics(.unicodeScalar)
        for match in text.matches(of: tag) {
            if match.range.lowerBound > last { add(last..<match.range.lowerBound, beforeTag: true) }
            sawTag = true
            last = match.range.upperBound
            let marker = String(match.output.0)
            if let slot = match.output.1 {
                parts.append(.tool(slot: Int(slot) ?? 0, marker: marker))
            } else {
                reading = !marker.hasPrefix("</")
            }
        }
        if last < text.endIndex { add(last..<text.endIndex, beforeTag: false) }
        return parts
    }

    /// Removes only the blank line that separates a tag from its text.
    private static func stripSeparators(_ text: String, afterTag: Bool, beforeTag: Bool) -> String {
        var scalars = text.unicodeScalars
        for _ in 0..<2 where afterTag && scalars.first == "\n" { scalars.removeFirst() }
        for _ in 0..<2 where beforeTag && scalars.last == "\n" { scalars.removeLast() }
        return String(scalars)
    }

    /// Prose that looks like a marker gets a backslash, so it stays prose.
    private static func escape(_ text: String) -> String {
        text.replacing(#/<(\/?)(\\*)THINK>/#.matchingSemantics(.unicodeScalar)) { "<\($0.1)\\\($0.2)THINK>" }
            .replacing(#/<(\\*)TOOL ([0-9]+: )/#.matchingSemantics(.unicodeScalar)) { "<\\\($0.1)TOOL \($0.2)" }
    }

    private static func unescape(_ text: String) -> String {
        text.replacing(#/<(\/?)\\(\\*)THINK>/#.matchingSemantics(.unicodeScalar)) { "<\($0.1)\($0.2)THINK>" }
            .replacing(#/<\\(\\*)TOOL ([0-9]+: )/#.matchingSemantics(.unicodeScalar)) { "<\($0.1)TOOL \($0.2)" }
    }

    /// Text and thinking whose text is a string (or missing); anything else
    /// is kept whole behind a marker.
    private static func isEditable(_ part: JSONValue) -> Bool {
        if part.string != nil { return true }
        guard ["text", "reasoning"].contains(part["type"].string ?? "") else { return false }
        let raw = rawText(of: part)
        return raw.isNull || raw.string != nil
    }

    private static func rawText(of part: JSONValue) -> JSONValue {
        isTruthy(part["text"]) ? part["text"] : part["content"]
    }

    private static func label(of part: JSONValue) -> String {
        let name = part["toolName"].string.flatMap { $0.isEmpty ? nil : $0 } ?? part["type"].string ?? ""
        let label = name.replacing(#/[<>\r\n]+/#.matchingSemantics(.unicodeScalar), with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? "tool" : label
    }

    /// JavaScript truthiness, which the web app's checks rely on.
    private static func isTruthy(_ value: JSONValue) -> Bool {
        switch value {
        case .null: return false
        case .bool(let value): return value
        case .number(let value): return value != 0 && !value.isNaN
        case .string(let value): return !value.isEmpty
        case .array, .object: return true
        }
    }
}
