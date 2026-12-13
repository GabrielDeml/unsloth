// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// One passage a document search returned, read from the source map the
/// server appends to the result for the card (the model never sees it).
struct KnowledgeSource: Equatable, Identifiable {
    var id: String
    var filename: String
    var page: Int?
    var score: Double?
    var text: String
    var documentID: String?

    /// Reads row `index` of the source map the way the web app does: a
    /// missing name becomes "Source N", a missing number is no number.
    init(row: JSONValue, index: Int) {
        filename = row["filename"].string ?? "Source \(index + 1)"
        if case .number(let value) = row["page"], value.isFinite { page = Int(exactly: value) }
        if case .number(let value) = row["score"], value.isFinite { score = value }
        text = row["text"].string ?? ""
        documentID = row["documentId"].string
        id = row["chunkId"].string ?? "\(filename)-\(index)"
    }

    /// The key its document goes by: its id, else its file name.
    var documentKey: String { documentID ?? filename }

    /// An empty chunk would be a blank box, so it is not a passage.
    var isPassage: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// What a document search found, grouped for the card.
struct KnowledgeResults: Equatable {
    var sources: [KnowledgeSource]

    /// Passages with text; empty chunks are left out of the count.
    var passageCount: Int { sources.filter(\.isPassage).count }

    /// One entry per document, its best-scoring passage, in first-seen order.
    var documents: [KnowledgeSource] {
        var order: [String] = []
        var best: [String: KnowledgeSource] = [:]
        for source in sources {
            let key = source.documentKey
            guard let previous = best[key] else {
                order.append(key)
                best[key] = source
                continue
            }
            if (source.score ?? -.infinity) > (previous.score ?? -.infinity) { best[key] = source }
        }
        return order.compactMap { best[$0] }
    }

    /// Each document's cited pages, ascending and without repeats.
    func pages(of document: KnowledgeSource) -> [Int] {
        let key = document.documentKey
        return Array(Set(sources.filter { $0.documentKey == key }.compactMap(\.page))).sorted()
    }

    /// The passages in the order the model got them, each with its number
    /// in that result (an empty chunk keeps its number).
    var numberedPassages: [NumberedPassage] {
        sources.enumerated().compactMap { index, source in
            source.isPassage ? NumberedPassage(number: index + 1, source: source) : nil
        }
    }

    struct NumberedPassage: Identifiable {
        var number: Int
        var source: KnowledgeSource
        var id: Int { number }
    }

    /// "report.pdf · pp.1–3, 7": the file, then the pages it was cited at.
    static func label(_ document: KnowledgeSource, pages: [Int]) -> String {
        if !pages.isEmpty { return "\(document.filename) · \(pageLabel(pages))" }
        return document.page.map { "\(document.filename) · p.\($0)" } ?? document.filename
    }

    /// "p.3", "p.1–5" or "pp.1–3, 7": runs of pages become ranges.
    static func pageLabel(_ pages: [Int]) -> String {
        var runs: [String] = []
        var i = 0
        while i < pages.count {
            var end = i
            while end + 1 < pages.count, pages[end + 1] == pages[end] + 1 { end += 1 }
            runs.append(end == i ? "\(pages[i])" : "\(pages[i])–\(pages[end])")
            i = end + 1
        }
        return (runs.count > 1 ? "pp." : "p.") + runs.joined(separator: ", ")
    }

    // MARK: Passage text

    /// A passage as read: blank lines folded, and for a PDF the `#` marks
    /// its Markdown conversion adds, outside code blocks. Code and config
    /// files keep their `#` comments.
    static func passageText(_ text: String, filename: String) -> String {
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if filename.lowercased().hasSuffix(".pdf") {
            let fenced = fencedLines(lines)
            lines = lines.enumerated().map { index, line in
                fenced[index] ? line : line.replacingOccurrences(of: #"^#{1,6}[ \t]+"#, with: "", options: .regularExpression)
            }
        }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\n(?:[ \t]*\n)+"#, with: "\n", options: .regularExpression)
    }

    /// Long passages start cut to a few lines.
    static func needsClamp(_ text: String) -> Bool {
        text.utf16.count > 450 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 4
    }

    /// Which lines sit inside a ``` block. The PDF converter puts code on
    /// the line after an opening fence and a blank line after a closing
    /// one, so a closing fence seen first means the chunk began in a block.
    private static func fencedLines(_ lines: [String]) -> [Bool] {
        var fenced = Array(repeating: false, count: lines.count)
        var inside = false
        var seenFence = false
        for (index, line) in lines.enumerated() {
            guard line.range(of: #"^[ \t]*```"#, options: .regularExpression) != nil else {
                fenced[index] = inside
                continue
            }
            let next = index + 1 < lines.count ? lines[index + 1] : ""
            let opens = line.range(of: #"^[ \t]*```\S"#, options: .regularExpression) != nil
                || !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !(opens || seenFence) {
                for earlier in 0..<index { fenced[earlier] = true }
            }
            inside = opens
            seenFence = true
        }
        return fenced
    }
}
