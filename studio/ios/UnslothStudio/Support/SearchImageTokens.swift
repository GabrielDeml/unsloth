// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The code in a reply's Markdown: fenced blocks and inline code spans, as
/// UTF-16 ranges in order. A picture token inside code is text, not a picture.
enum MarkdownCode {
    private static let newline = UInt16(UInt8(ascii: "\n"))
    private static let backtick = UInt16(UInt8(ascii: "`"))
    private static let tilde = UInt16(UInt8(ascii: "~"))
    private static let space = UInt16(UInt8(ascii: " "))
    private static let tab = UInt16(UInt8(ascii: "\t"))
    private static let quote = UInt16(UInt8(ascii: ">"))

    static func regions(in text: String) -> [NSRange] {
        let units = Array(text.utf16)
        let fences = fencedBlocks(units)
        var regions: [NSRange] = []
        var nextFence = 0
        var index = 0
        while index < units.count {
            if nextFence < fences.count, index >= fences[nextFence].location {
                regions.append(fences[nextFence])
                index = NSMaxRange(fences[nextFence])
                nextFence += 1
                continue
            }
            guard units[index] == backtick else { index += 1; continue }
            let length = run(of: backtick, in: units, from: index)
            let limit = nextFence < fences.count ? fences[nextFence].location : units.count
            if let close = spanCloser(length: length, in: units, from: index + length, before: limit) {
                regions.append(NSRange(location: index, length: close + length - index))
                index = close + length
            } else {
                index += length
            }
        }
        return regions
    }

    /// Whether `location` falls inside one of `regions`.
    static func contains(_ regions: [NSRange], _ location: Int) -> Bool {
        var low = 0
        var high = regions.count - 1
        while low <= high {
            let middle = (low + high) / 2
            if location < regions[middle].location {
                high = middle - 1
            } else if location >= NSMaxRange(regions[middle]) {
                low = middle + 1
            } else {
                return true
            }
        }
        return false
    }

    /// ``` and ~~~ blocks, from the opening line to the end of the closing
    /// one, or to the end of the text while one is still open. Fences in
    /// list items and quotes count too.
    private static func fencedBlocks(_ units: [UInt16]) -> [NSRange] {
        var blocks: [NSRange] = []
        var open: (start: Int, marker: UInt16, length: Int)?
        var lineStart = 0
        while lineStart <= units.count {
            var lineEnd = lineStart
            while lineEnd < units.count, units[lineEnd] != newline { lineEnd += 1 }
            let body = fencePrefixEnd(units, from: lineStart, to: lineEnd)
            let marker = body < lineEnd ? units[body] : 0
            let length = marker == backtick || marker == tilde ? run(of: marker, in: units, from: body) : 0
            let rest = units[min(body + length, lineEnd)..<lineEnd]
            if let fence = open {
                if marker == fence.marker, length >= fence.length,
                   rest.allSatisfy({ $0 == space || $0 == tab }) {
                    blocks.append(NSRange(location: fence.start, length: lineEnd - fence.start))
                    open = nil
                }
            } else if length >= 3, marker == tilde || !rest.contains(backtick) {
                // A backtick line with more backticks after it ("```code```") is inline code.
                open = (lineStart, marker, length)
            }
            lineStart = lineEnd + 1
        }
        if let fence = open {
            blocks.append(NSRange(location: fence.start, length: units.count - fence.start))
        }
        return blocks
    }

    /// The first character of a line after its indentation, quote marks and
    /// list markers ("- ", "1. ", "2) "), which may all precede a fence.
    private static func fencePrefixEnd(_ units: [UInt16], from lineStart: Int, to lineEnd: Int) -> Int {
        var index = lineStart
        while index < lineEnd {
            let unit = units[index]
            if unit == space || unit == tab || unit == quote {
                index += 1
                continue
            }
            var marker = index
            if unit == 0x2D || unit == 0x2A || unit == 0x2B {  // - * +
                marker += 1
            } else {
                while marker < lineEnd, marker - index < 9, (0x30...0x39).contains(units[marker]) { marker += 1 }
                guard marker > index, marker < lineEnd, units[marker] == 0x2E || units[marker] == 0x29 else { break }  // . )
                marker += 1
            }
            guard marker < lineEnd, units[marker] == space || units[marker] == tab else { break }
            index = marker + 1
        }
        return index
    }

    /// Where a run of exactly `length` backticks closes a code span, within
    /// its paragraph: a blank line or the next fenced block ends the search.
    private static func spanCloser(length: Int, in units: [UInt16], from start: Int, before limit: Int) -> Int? {
        var index = start
        while index < limit {
            let unit = units[index]
            if unit == backtick {
                let closing = run(of: backtick, in: units, from: index)
                if closing == length { return index }
                index += closing
            } else if unit == newline {
                var next = index + 1
                while next < limit, units[next] == space || units[next] == tab { next += 1 }
                if next >= limit || units[next] == newline { return nil }
                index = next
            } else {
                index += 1
            }
        }
        return nil
    }

    private static func run(of unit: UInt16, in units: [UInt16], from start: Int) -> Int {
        var end = start
        while end < units.count, units[end] == unit { end += 1 }
        return end - start
    }
}

/// Places search pictures the model asked for after writing its answer
/// (`image_queries`), as the web app does: each picture whose subject the
/// answer names, and that no token already shows, goes under the block that
/// first names it. Only for finished replies, so the text does not jump.
enum SubjectImages {
    /// The reply's text parts with tokens added; `pictures` in the order the
    /// searches returned them.
    static func place(in parts: [String], pictures: [SearchImage]) -> [String] {
        let tokenParts = parts.map { ($0, MarkdownCode.regions(in: $0)) }
        var seen: Set<String> = []
        var subjects: [(mention: NSRegularExpression, id: String)] = []
        for picture in pictures {
            guard let key = picture.subject?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !key.isEmpty, seen.insert(key).inserted else { continue }
            // A token the model wrote outside code already shows this picture.
            let shown = tokenParts.contains { text, code in
                tokenOutsideCode(in: text, id: picture.id, code: code)
            }
            if !shown { subjects.append((mention(key), picture.id)) }
        }
        guard !subjects.isEmpty else { return parts }
        var placed: [String] = []
        for index in parts.indices {
            let preceding = parts[..<index].joined(separator: "\n\n")
            placed.append(place(subjects, in: parts[index], code: tokenParts[index].1, preceding: preceding))
        }
        return placed
    }

    private static func place(
        _ subjects: [(mention: NSRegularExpression, id: String)], in text: String, code: [NSRange], preceding: String
    ) -> String {
        let source = text as NSString
        let precedingCode = MarkdownCode.regions(in: preceding)
        let math = displayMath(in: text)
        var insertions: [(at: Int, order: Int, chunk: String)] = []
        for (order, subject) in subjects.enumerated() {
            // Named in an earlier part of the reply: the picture belongs there.
            guard firstMention(subject.mention, in: preceding, code: precedingCode) == nil,
                  let at = firstMention(subject.mention, in: text, code: code) else { continue }
            let lineStart = source.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: at)).location
            let start = lineStart == NSNotFound ? 0 : lineStart + 1
            let newline = source.range(of: "\n", range: NSRange(location: at, length: source.length - at)).location
            let lineEnd = newline == NSNotFound ? source.length : newline
            let line = source.substring(with: NSRange(location: start, length: lineEnd - start))
            let token = "[[img:\(subject.id)]]"
            if matches(headingLine, line) {
                insertions.append((lineEnd, order, "\n\n" + token))
            } else if let marker = listMarker.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
                // Indented to the item's content, so the picture stays in the item.
                let indent = String(repeating: " ", count: marker.range(at: 1).length)
                insertions.append((blockEnd(source, from: at, math: math), order, "\n\n" + indent + token))
            } else {
                insertions.append((blockEnd(source, from: at, math: math), order, "\n\n" + token))
            }
        }
        guard !insertions.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for insertion in insertions.sorted(by: { $0.at != $1.at ? $0.at > $1.at : $0.order < $1.order }) {
            result.insert(insertion.chunk, at: insertion.at)
        }
        return result as String
    }

    /// The subject as a whole word or phrase, in any case.
    private static func mention(_ key: String) -> NSRegularExpression {
        let escaped = NSRegularExpression.escapedPattern(for: key)
        return try! NSRegularExpression(
            pattern: #"(^|[^\p{L}\p{N}])"# + escaped + #"(?![\p{L}\p{N}])"#, options: [.caseInsensitive]
        )
    }

    /// Where the first mention outside code starts.
    private static func firstMention(_ pattern: NSRegularExpression, in text: String, code: [NSRange]) -> Int? {
        guard !text.isEmpty else { return nil }
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
            let at = match.range.location + match.range(at: 1).length
            if !MarkdownCode.contains(code, at) { return at }
        }
        return nil
    }

    private static func tokenOutsideCode(in text: String, id: String, code: [NSRange]) -> Bool {
        let source = text as NSString
        var search = NSRange(location: 0, length: source.length)
        while true {
            let found = source.range(of: "[[img:\(id)]]", range: search)
            guard found.location != NSNotFound else { return false }
            if !MarkdownCode.contains(code, found.location) { return true }
            search = NSRange(location: found.location + 1, length: source.length - found.location - 1)
        }
    }

    /// Models wrap a list item or paragraph over several lines, so the
    /// picture goes where its block ends: before the next blank line, list
    /// item, heading or fence that is not inside display math.
    private static func blockEnd(_ source: NSString, from index: Int, math: [NSRange]) -> Int {
        var at = source.range(of: "\n", range: NSRange(location: index, length: source.length - index)).location
        while at != NSNotFound {
            let after = at + 1
            let next = source.range(of: "\n", range: NSRange(location: after, length: source.length - after)).location
            let line = source.substring(with: NSRange(location: after, length: (next == NSNotFound ? source.length : next) - after))
            if matches(blockBreak, line), !MarkdownCode.contains(math, after) { return at }
            at = next
        }
        return source.length
    }

    private static func displayMath(in text: String) -> [NSRange] {
        guard text.contains("$$") || text.contains("\\[") else { return [] }
        return displayMathPattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .map(\.range)
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static let listMarker = try! NSRegularExpression(pattern: #"^(\s*(?:[-*+•]|\d{1,2}[.)])\s+)"#)
    private static let headingLine = try! NSRegularExpression(pattern: #"^\s*#{1,6}\s"#)
    private static let blockBreak = try! NSRegularExpression(
        pattern: #"^(?:\s*$|\s*(?:[-*+•]|\d{1,2}[.)])\s|\s*#{1,6}\s|\s*(?:```|~~~))"#
    )
    /// Bounded, so an unclosed `$$` cannot make the search run on.
    private static let displayMathPattern = try! NSRegularExpression(
        pattern: #"\$\$[\s\S]{0,4096}?\$\$|\\\[[\s\S]{0,4096}?\\\]"#
    )
}
