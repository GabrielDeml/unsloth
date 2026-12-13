// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation

/// Finds chats by title and by what was said in them, the way the web app's
/// search does. The server has no search endpoint, so the newest chats'
/// messages are read in batches and kept in memory for this session. Every
/// word of the query must appear; chats whose title or questions match come
/// before chats that match only in replies.
@MainActor
@Observable
final class ChatSearch {
    /// One row of the chat list: a chat, or both panes of a compare chat.
    struct Candidate: Sendable {
        let rowID: String
        let title: String
        let createdAt: Date
        let threadIDs: [String]
    }

    struct Hit: Identifiable, Equatable, Sendable {
        let rowID: String
        /// The line around the match, when it is in the messages, not the title.
        let snippet: String?
        var id: String { rowID }
    }

    /// Matches for `answeredQuery`, best first.
    private(set) var hits: [Hit] = []
    private(set) var answeredQuery = ""
    private(set) var isIndexing = false

    /// The web app's bounds: messages are read for the newest 200 chats, 20
    /// per request; older chats match by title only.
    private static let indexedThreadLimit = 200
    private static let threadsPerRequest = 20

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private var index: [String: IndexedThread] = [:]
    @ObservationIgnored private var query = ""
    @ObservationIgnored private var candidates: [Candidate] = []
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var matchTask: Task<Void, Never>?
    @ObservationIgnored private var session = 0

    init(api: APIClient) {
        self.api = api
    }

    /// Searches again for a new query or a changed chat list. Title matches
    /// show at once; matches in messages follow as the index fills.
    func update(query: String, threads: [ChatThread]) {
        self.query = query
        candidates = Self.candidates(from: threads)
        rematch(after: .milliseconds(120))
    }

    /// Reads the messages of the newest chats that are not indexed yet, or
    /// changed since. Cheap to call again: a running pass is reused.
    func prepare(threads: [ChatThread]) {
        guard indexTask == nil else { return }
        let newest = Array(threads.prefix(Self.indexedThreadLimit))
        let keep = Set(newest.map(\.id))
        index = index.filter { keep.contains($0.key) }
        let stale = newest.filter { index[$0.id]?.updatedAt != $0.updatedAt }
        guard !stale.isEmpty else { return }

        isIndexing = true
        let session = self.session
        indexTask = Task { [weak self] in
            for start in stride(from: 0, to: stale.count, by: Self.threadsPerRequest) {
                let batch = Array(stale[start..<min(start + Self.threadsPerRequest, stale.count)])
                guard let self, self.session == session, !Task.isCancelled else { return }
                // A batch that fails is skipped; its chats still match by title
                // and are read again on the next search.
                guard let json = try? await self.api.send(
                    "POST", "/api/chat/messages:batch",
                    body: ["threadIds": batch.map(\.id), "view": "search"],
                    timeout: 30
                ) else { continue }
                let entries = await Self.indexEntries(json["messagesByThreadId"], for: batch)
                guard self.session == session, !Task.isCancelled else { return }
                self.index.merge(entries) { _, new in new }
                self.rematch(after: nil)
            }
            guard let self, self.session == session else { return }
            self.indexTask = nil
            self.isIndexing = false
        }
    }

    /// Forgets everything: on sign-out or when the app moves to another server.
    func reset() {
        session += 1
        indexTask?.cancel()
        indexTask = nil
        matchTask?.cancel()
        matchTask = nil
        index = [:]
        query = ""
        candidates = []
        hits = []
        answeredQuery = ""
        isIndexing = false
    }

    private func rematch(after delay: Duration?) {
        matchTask?.cancel()
        let query = self.query
        let terms = Self.terms(query)
        guard !terms.isEmpty else {
            matchTask = nil
            hits = []
            answeredQuery = query
            return
        }
        let candidates = self.candidates
        let index = self.index
        matchTask = Task { [weak self] in
            if let delay {
                // Typing quickly runs one search for the last keystroke.
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            let found = await Self.match(terms, in: candidates, index: index)
            guard !Task.isCancelled, let self else { return }
            self.hits = found
            self.answeredQuery = query
        }
    }

    private static func candidates(from threads: [ChatThread]) -> [Candidate] {
        var order: [String] = []
        var rows: [String: Candidate] = [:]
        for thread in threads {
            if let row = rows[thread.rowID] {
                rows[thread.rowID] = Candidate(
                    rowID: row.rowID,
                    title: row.title,
                    createdAt: max(row.createdAt, thread.createdAt),
                    threadIDs: row.threadIDs + [thread.id]
                )
            } else {
                order.append(thread.rowID)
                rows[thread.rowID] = Candidate(
                    rowID: thread.rowID, title: thread.title,
                    createdAt: thread.createdAt, threadIDs: [thread.id]
                )
            }
        }
        return order.compactMap { rows[$0] }
    }
}

// MARK: - Matching (off the main thread)

/// What a chat said, ready to match: folded text for speed and the original
/// for showing a snippet.
struct IndexedThread: Sendable {
    struct Message: Sendable {
        let isUser: Bool
        let text: String
    }

    let updatedAt: Date
    let userText: [UInt8]
    let replyText: [UInt8]
    /// Questions, then replies, each newest first.
    let messages: [Message]
}

extension ChatSearch {
    /// Per chat: questions are kept before replies when a long chat is cut.
    nonisolated private static let questionBudget = 16_000
    nonisolated private static let chatBudget = 48_000

    /// The query's words, folded the way the text is.
    nonisolated static func terms(_ query: String) -> [String] {
        fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Lower case without accents, as the web app's `foldSearchText`.
    nonisolated static func fold(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 0x80 }) { return text.lowercased() }
        var scalars = String.UnicodeScalarView()
        for scalar in text.decomposedStringWithCompatibilityMapping.unicodeScalars
        where !(0x300...0x36F).contains(scalar.value) {
            scalars.append(scalar)
        }
        return String(scalars).precomposedStringWithCanonicalMapping.lowercased()
    }

    nonisolated static func match(
        _ terms: [String], in candidates: [Candidate], index: [String: IndexedThread]
    ) async -> [Hit] {
        let needles = terms.map { Array($0.utf8) }
        var questionHits: [(Candidate, [IndexedThread])] = []
        var replyHits: [(Candidate, [IndexedThread])] = []
        for (position, candidate) in candidates.enumerated() {
            if position % 50 == 0, Task.isCancelled { return [] }
            let title = Array(fold(candidate.title).utf8)
            let entries = candidate.threadIDs.compactMap { index[$0] }
            var inQuestions = true
            var anywhere = true
            for needle in needles {
                if contains(title, needle) || entries.contains(where: { contains($0.userText, needle) }) { continue }
                inQuestions = false
                if !entries.contains(where: { contains($0.replyText, needle) }) {
                    anywhere = false
                    break
                }
            }
            if inQuestions {
                questionHits.append((candidate, entries))
            } else if anywhere {
                replyHits.append((candidate, entries))
            }
        }
        let byNewest: ((Candidate, [IndexedThread]), (Candidate, [IndexedThread])) -> Bool = {
            $0.0.createdAt > $1.0.createdAt
        }
        var hits: [Hit] = []
        for (group, questionsOnly) in [(questionHits.sorted(by: byNewest), true), (replyHits.sorted(by: byNewest), false)] {
            for (candidate, entries) in group {
                if Task.isCancelled { return [] }
                hits.append(Hit(
                    rowID: candidate.rowID,
                    snippet: snippet(terms, title: candidate.title, entries: entries, questionsOnly: questionsOnly)
                ))
            }
        }
        return hits
    }

    /// The line around the first word the title does not explain.
    nonisolated private static func snippet(
        _ terms: [String], title: String, entries: [IndexedThread], questionsOnly: Bool
    ) -> String? {
        let foldedTitle = fold(title)
        guard let term = terms.first(where: { !foldedTitle.contains($0) }) else { return nil }
        let messages = entries.flatMap(\.messages).filter { !questionsOnly || $0.isUser }
        for message in messages {
            guard let range = message.text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
            else { continue }
            let text = message.text
            var start = text.index(range.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
            // Start on a word, unless the match itself is the cut word.
            if start > text.startIndex, let space = text[start..<range.lowerBound].firstIndex(of: " ") {
                start = text.index(after: space)
            }
            let end = text.index(range.upperBound, offsetBy: 100, limitedBy: text.endIndex) ?? text.endIndex
            var line = String(text[start..<end])
            if start > text.startIndex { line = "…" + line }
            if end < text.endIndex { line += "…" }
            return line
        }
        return nil
    }

    nonisolated private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        guard haystack.count >= needle.count else { return false }
        return haystack.withUnsafeBytes { hay in
            needle.withUnsafeBytes { pin in
                memmem(hay.baseAddress, hay.count, pin.baseAddress, pin.count) != nil
            }
        }
    }

    // MARK: Indexing

    nonisolated static func indexEntries(
        _ byThread: JSONValue, for threads: [ChatThread]
    ) async -> [String: IndexedThread] {
        var entries: [String: IndexedThread] = [:]
        for thread in threads {
            let messages = byThread[thread.id]
            // A chat the answer leaves out is read again next time.
            guard !messages.isNull else { continue }
            entries[thread.id] = indexEntry(messages.array, updatedAt: thread.updatedAt)
        }
        return entries
    }

    nonisolated static func indexEntry(_ messages: [JSONValue], updatedAt: Date) -> IndexedThread {
        let newestFirst = messages.sorted { ($0["createdAt"].double ?? 0) > ($1["createdAt"].double ?? 0) }
        var kept: [IndexedThread.Message] = []
        var questionChars = 0
        var totalChars = 0
        // Questions first, so a long run of replies cannot push them out.
        for wantUser in [true, false] {
            for message in newestFirst where (message["role"].string == "user") == wantUser {
                let text = searchableText(message)
                guard !text.isEmpty else { continue }
                var room = chatBudget - totalChars
                if wantUser { room = min(room, questionBudget - questionChars) }
                guard room > 0 else { break }
                let clipped = text.count > room ? String(text.prefix(room)) : text
                kept.append(IndexedThread.Message(isUser: wantUser, text: clipped))
                totalChars += clipped.count
                if wantUser { questionChars += clipped.count }
            }
        }
        let user = kept.filter(\.isUser).map { fold($0.text) }.joined(separator: " ")
        let replies = kept.filter { !$0.isUser }.map { fold($0.text) }.joined(separator: " ")
        return IndexedThread(
            updatedAt: updatedAt,
            userText: Array(user.utf8),
            replyText: Array(replies.utf8),
            messages: kept
        )
    }

    /// The text the web index reads from a message: what was written, the
    /// reasoning, tool names, arguments and results, sources, and pasted
    /// text attachments. Images and other binary payloads are left out.
    nonisolated static func searchableText(_ message: JSONValue) -> String {
        var pieces: [String] = []
        for attachment in message["attachments"].array {
            for part in attachment["content"].array where part["type"].string == "text" {
                if let text = part["text"].string, text.hasPrefix("<pasted_text name=") {
                    pieces.append(unwrapPastedText(text))
                }
            }
        }
        let content = message["content"]
        if let text = content.string { pieces.append(text) }
        for part in content.array {
            switch part["type"].string {
            case "text", "reasoning":
                if let text = part["text"].string { pieces.append(text) }
            case "thinking":
                if let text = part["thinking"].string ?? part["text"].string { pieces.append(text) }
            case "tool-call":
                if let name = part["toolName"].string { pieces.append(name) }
                if let arguments = part["argsText"].string {
                    pieces.append(arguments)
                } else {
                    pieces.append(flatten(part["args"]))
                }
                pieces.append(flatten(part["result"]))
            case "source":
                if let title = part["title"].string { pieces.append(title) }
                if let url = part["url"].string { pieces.append(url) }
            default:
                break
            }
        }
        let joined = pieces.map(withoutBinary).joined(separator: " ")
        return joined.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    nonisolated private static func flatten(_ value: JSONValue, depth: Int = 0) -> String {
        guard depth <= 4 else { return "" }
        switch value {
        case .string(let text):
            return text
        case .array(let items):
            return items.map { flatten($0, depth: depth + 1) }.joined(separator: " ")
        case .object(let fields):
            return fields.compactMap { key, item -> String? in
                let lower = key.lowercased()
                let binary = lower.contains("b64") || lower.contains("base64")
                    || ["image", "images", "audio", "video"].contains(lower)
                return binary ? nil : flatten(item, depth: depth + 1)
            }.joined(separator: " ")
        default:
            return ""
        }
    }

    /// `<pasted_text name=…>` header and closing tag around a pasted text.
    nonisolated private static func unwrapPastedText(_ text: String) -> String {
        guard let header = text.firstIndex(of: "\n") else { return text }
        var body = text[text.index(after: header)...]
        if body.hasSuffix("\n</pasted_text>") { body = body.dropLast("\n</pasted_text>".count) }
        return String(body)
    }

    /// Drops inline image markers and long base64 runs (data URLs, encoded
    /// files), which only bloat the index.
    nonisolated private static func withoutBinary(_ text: String) -> String {
        var text = text
        for marker in ["\n__IMAGES__:", "\n__MCP_IMAGES__:"] {
            if let range = text.range(of: marker) { text = String(text[..<range.lowerBound]) }
        }
        let bytes = Array(text.utf8)
        func isBase64(_ byte: UInt8) -> Bool {
            (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x30 && byte <= 0x39) || byte == 0x2B || byte == 0x2F
        }
        var output: [UInt8] = []
        var index = 0
        var copied = 0
        while index < bytes.count {
            guard isBase64(bytes[index]) else {
                index += 1
                continue
            }
            let start = index
            while index < bytes.count, isBase64(bytes[index]) { index += 1 }
            guard index - start >= 120 else { continue }
            var pad = 0
            while pad < 2, index < bytes.count, bytes[index] == 0x3D {
                index += 1
                pad += 1
            }
            output.append(contentsOf: bytes[copied..<start])
            output.append(0x20)
            copied = index
        }
        guard copied > 0 else { return text }
        output.append(contentsOf: bytes[copied...])
        return String(decoding: output, as: UTF8.self)
    }
}
