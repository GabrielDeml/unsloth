// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A small block-level Markdown parser tuned for LLM chat output.
///
/// Inline styling (bold, italic, code spans, links) is left to
/// `AttributedString(markdown:)`; this parser only splits text into blocks so
/// code fences, tables and lists can get native layouts. It tolerates the
/// unterminated constructs that show up while a reply is still streaming.
enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String, text: String)
    case math(String)
    case quote([MarkdownBlock])
    case list([MarkdownListItem])
    case table(header: [String], rows: [[String]])
    case rule
    case image(MarkdownImage)
}

/// A picture drawn as its own block: a web search result named by a
/// `[[img:<id>]]` token, or a Markdown image (`![alt](source)`).
enum MarkdownImage: Equatable {
    case search(id: String)
    case link(alt: String, source: String)
}

struct MarkdownListItem: Equatable {
    var depth: Int
    var marker: String
    var text: String
    /// Blocks nested under the item (code fences, quotes, …).
    var children: [MarkdownBlock]
}

enum MarkdownParser {
    /// Quotes and list children recurse, in the parser and again as nested
    /// views, and a model stuck repeating ">" would otherwise nest without
    /// limit. Past this depth quote and list markers are left as plain text.
    private static let maxNestingDepth = 8

    static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        guard source.contains("[^") else { return parse(lines: lines, depth: 0) }
        let (body, notes) = takingFootnotes(from: lines)
        let blocks = parse(lines: body, depth: 0)
        return notes.isEmpty ? blocks : blocks + [.rule, .list(notes)]
    }

    // MARK: Footnotes

    /// GFM footnotes, as the web app shows them: each `[^id]` that has a
    /// `[^id]: text` definition becomes a small number, in the order first
    /// referenced, and the definitions become a numbered list at the end.
    /// Definitions nothing refers to are dropped, as in GFM.
    private static func takingFootnotes(from lines: [String]) -> ([String], [MarkdownListItem]) {
        var definitions: [String: String] = [:]
        var body: [String] = []
        var openFence: String?
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = openFence {
                if isFenceClosing(trimmed, marker: marker) { openFence = nil }
            } else if let fence = fenceOpening(trimmed) {
                openFence = fence.marker
            } else if leadingSpaces(line) < 4, let (id, text) = footnoteDefinition(trimmed) {
                var note = [text]
                // Lines indented under the definition carry it on.
                while index + 1 < lines.count, leadingSpaces(lines[index + 1]) >= 4 {
                    index += 1
                    note.append(lines[index].trimmingCharacters(in: .whitespaces))
                }
                if definitions[id] == nil { definitions[id] = note.joined(separator: "\n") }
                index += 1
                continue
            }
            body.append(line)
            index += 1
        }
        guard !definitions.isEmpty else { return (lines, []) }

        var numbers: [String: Int] = [:]
        openFence = nil
        for position in body.indices {
            let trimmed = body[position].trimmingCharacters(in: .whitespaces)
            if let marker = openFence {
                if isFenceClosing(trimmed, marker: marker) { openFence = nil }
                continue
            }
            if let fence = fenceOpening(trimmed) {
                openFence = fence.marker
                continue
            }
            guard body[position].contains("[^") else { continue }
            body[position] = numberingFootnoteReferences(in: body[position], definitions: definitions, numbers: &numbers)
        }
        let notes = numbers.sorted { $0.value < $1.value }.map { id, number in
            MarkdownListItem(depth: 0, marker: "\(number).", text: definitions[id] ?? "", children: [])
        }
        return (body, notes)
    }

    /// `[^id]: text` at the start of a line.
    private static func footnoteDefinition(_ trimmed: String) -> (id: String, text: String)? {
        guard trimmed.hasPrefix("[^"), let close = trimmed.firstIndex(of: "]") else { return nil }
        let id = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close]
        let rest = trimmed[trimmed.index(after: close)...]
        guard !id.isEmpty, !id.contains(where: \.isWhitespace), rest.hasPrefix(":") else { return nil }
        return (id.lowercased(), rest.dropFirst().trimmingCharacters(in: .whitespaces))
    }

    /// The scheme of the link a footnote number becomes; the view showing
    /// the reply opens the note when it is tapped.
    static let footnoteScheme = "unsloth-footnote"

    /// The footnote number a tapped link stands for.
    static func footnoteNumber(_ url: URL) -> Int? {
        guard url.scheme == footnoteScheme else { return nil }
        return Int(url.absoluteString.dropFirst(footnoteScheme.count + 1))
    }

    /// The line with each defined `[^id]` outside code spans turned into a
    /// superscript number, linked to its note unless it sits inside
    /// brackets (a link's text, which cannot hold another link).
    private static func numberingFootnoteReferences(
        in line: String, definitions: [String: String], numbers: inout [String: Int]
    ) -> String {
        var result = ""
        var rest = Substring(line)
        var inCode = false
        var openBrackets = 0
        while let character = rest.first {
            if character == "`" { inCode.toggle() }
            if !inCode, rest.hasPrefix("[^"), let close = rest.firstIndex(of: "]") {
                let id = rest[rest.index(rest.startIndex, offsetBy: 2)..<close].lowercased()
                if !id.isEmpty, !id.contains(where: \.isWhitespace), definitions[id] != nil {
                    let number = numbers[id] ?? numbers.count + 1
                    numbers[id] = number
                    // The link inside the tag: after a "!", "![" would start an image.
                    result += openBrackets == 0
                        ? "<sup>[\(number)](\(footnoteScheme):\(number))</sup>"
                        : "<sup>\(number)</sup>"
                    rest = rest[rest.index(after: close)...]
                    continue
                }
            }
            if !inCode, character == "[" { openBrackets += 1 }
            if !inCode, character == "]" { openBrackets = max(openBrackets - 1, 0) }
            result.append(character)
            rest = rest.dropFirst()
        }
        return result
    }

    private static func parse(lines: [String], depth: Int) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        // Picture tokens taken out of the paragraph, drawn after it.
        var paragraphImages: [MarkdownImage] = []
        var index = 0

        func flushParagraph() {
            let text = paragraph.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            paragraph.removeAll()
            blocks += paragraphImages.map(MarkdownBlock.image)
            paragraphImages.removeAll()
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            if let fence = fenceOpening(trimmed) {
                flushParagraph()
                let indent = leadingSpaces(line)
                var body: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if isFenceClosing(candidate, marker: fence.marker) {
                        index += 1
                        break
                    }
                    body.append(dropIndent(lines[index], upTo: indent))
                    index += 1
                }
                blocks.append(.code(language: fence.language, text: body.joined(separator: "\n")))
                continue
            }

            if let closer = mathOpening(trimmed) {
                flushParagraph()
                let opener = closer == "$$" ? "$$" : "\\["
                var body: [String] = []
                // Prose after the closing delimiter carries on as a paragraph.
                var tail = ""
                var candidate = String(trimmed.dropFirst(opener.count))
                while true {
                    index += 1
                    if let range = candidate.range(of: closer) {
                        body.append(String(candidate[..<range.lowerBound]))
                        tail = candidate[range.upperBound...].trimmingCharacters(in: .whitespaces)
                        break
                    }
                    body.append(candidate)
                    guard index < lines.count else { break }
                    candidate = lines[index]
                }
                let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { blocks.append(.math(text)) }
                if !tail.isEmpty { paragraph.append(tail) }
                continue
            }

            if let heading = heading(trimmed) {
                flushParagraph()
                let (text, images) = takingImageTokens(from: heading.text)
                if !text.isEmpty || images.isEmpty { blocks.append(.heading(level: heading.level, text: text)) }
                blocks += images.map(MarkdownBlock.image)
                index += 1
                continue
            }

            if isRule(trimmed) {
                flushParagraph()
                blocks.append(.rule)
                index += 1
                continue
            }

            if trimmed.hasPrefix(">"), depth < maxNestingDepth {
                flushParagraph()
                var inner: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    var body = candidate.dropFirst()
                    if body.hasPrefix(" ") { body = body.dropFirst() }
                    inner.append(String(body))
                    index += 1
                }
                blocks.append(.quote(parse(lines: inner, depth: depth + 1)))
                continue
            }

            if isTableRow(trimmed), index + 1 < lines.count,
               isTableSeparator(lines[index + 1].trimmingCharacters(in: .whitespaces)) {
                flushParagraph()
                // Pictures named in cells are drawn under the table.
                var tableImages: [MarkdownImage] = []
                func rowCells(_ row: String) -> [String] {
                    let cells = tableCells(row)
                    guard mayHoldImageToken(row) else { return cells }
                    return cells.map { cell in
                        let (text, images) = takingImageTokens(from: cell)
                        tableImages += images
                        return text
                    }
                }
                let header = rowCells(trimmed)
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    // A row that is still streaming has only its leading pipe.
                    guard isTableRow(candidate) || candidate.hasPrefix("|") else { break }
                    var cells = rowCells(candidate)
                    if cells.count < header.count {
                        cells += Array(repeating: "", count: header.count - cells.count)
                    }
                    rows.append(Array(cells.prefix(header.count)))
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
                blocks += tableImages.map(MarkdownBlock.image)
                continue
            }

            if depth < maxNestingDepth, listMarker(line) != nil {
                flushParagraph()
                let (items, next) = parseList(lines: lines, from: index, depth: depth)
                blocks.append(.list(items))
                index = next
                continue
            }

            if let images = imageLine(trimmed) {
                flushParagraph()
                blocks += images.map(MarkdownBlock.image)
                index += 1
                continue
            }

            let (text, images) = takingImageTokens(from: trimmed)
            if !text.isEmpty { paragraph.append(text) }
            paragraphImages += images
            index += 1
        }

        flushParagraph()
        return blocks
    }

    // MARK: Lists

    private struct Marker {
        var indent: Int
        var marker: String
        var contentOffset: Int
    }

    private static func listMarker(_ line: String) -> Marker? {
        let indent = leadingSpaces(line)
        let body = line.dropFirst(indentCharacterCount(line))
        guard let first = body.first else { return nil }

        if "-*+".contains(first) {
            let rest = body.dropFirst()
            guard rest.first == " " || rest.first == "\t" else { return nil }
            // "- [ ] task" / "- [x] task"
            let content = rest.dropFirst()
            if content.hasPrefix("[ ] ") {
                return Marker(indent: indent, marker: "☐", contentOffset: indentCharacterCount(line) + 6)
            }
            if content.lowercased().hasPrefix("[x] ") {
                return Marker(indent: indent, marker: "☑", contentOffset: indentCharacterCount(line) + 6)
            }
            return Marker(indent: indent, marker: "•", contentOffset: indentCharacterCount(line) + 2)
        }

        var digits = ""
        var cursor = body.startIndex
        while cursor < body.endIndex, body[cursor].isASCII, body[cursor].isNumber, digits.count < 9 {
            digits.append(body[cursor])
            cursor = body.index(after: cursor)
        }
        guard !digits.isEmpty, cursor < body.endIndex,
              body[cursor] == "." || body[cursor] == ")" else { return nil }
        let afterDelimiter = body.index(after: cursor)
        guard afterDelimiter < body.endIndex, body[afterDelimiter] == " " else { return nil }
        return Marker(
            indent: indent,
            marker: digits + ".",
            contentOffset: indentCharacterCount(line) + digits.count + 2
        )
    }

    private static func parseList(
        lines: [String], from start: Int, depth: Int
    ) -> ([MarkdownListItem], Int) {
        var items: [MarkdownListItem] = []
        var indentStack: [Int] = []
        var index = start
        // Lines belonging to the current item beyond its first line.
        var continuation: [String] = []
        var continuationIndent = 0
        // Marker of the fence `continuation` leaves open, updated per appended
        // line so a long fenced block is not rescanned for each of its lines.
        var openFence: String?

        func appendContinuation(_ line: String, trimmed: String) {
            if let marker = openFence {
                if isFenceClosing(trimmed, marker: marker) { openFence = nil }
            } else if let fence = fenceOpening(trimmed) {
                openFence = fence.marker
            }
            continuation.append(line)
        }

        func closeItem() {
            guard !items.isEmpty else { return }
            var textLines: [String] = []
            var childLines: [String] = []
            var inChildren = false
            for raw in continuation {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if !inChildren, !trimmed.isEmpty, fenceOpening(trimmed) == nil, !trimmed.hasPrefix(">"),
                   mathOpening(trimmed) == nil, !isTableRow(trimmed), imageLine(trimmed) == nil {
                    textLines.append(trimmed)
                } else {
                    inChildren = true
                    childLines.append(dropIndent(raw, upTo: continuationIndent))
                }
            }
            var lines: [String] = []
            for line in textLines {
                let (text, images) = takingImageTokens(from: line)
                if !text.isEmpty { lines.append(text) }
                items[items.count - 1].children += images.map(MarkdownBlock.image)
            }
            if !lines.isEmpty {
                items[items.count - 1].text += (items[items.count - 1].text.isEmpty ? "" : "\n") + lines.joined(separator: "\n")
            }
            while let last = childLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
                childLines.removeLast()
            }
            if !childLines.isEmpty {
                items[items.count - 1].children += parse(lines: childLines, depth: depth + 1)
            }
            continuation.removeAll()
            openFence = nil
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let marker = listMarker(line), !isRule(trimmed) {
                // A marker indented at least as far as the current item's content
                // inside a fenced child block is content, not a new item.
                if openFence != nil {
                    appendContinuation(line, trimmed: trimmed)
                    index += 1
                    continue
                }
                closeItem()
                while let last = indentStack.last, marker.indent < last { indentStack.removeLast() }
                if indentStack.last.map({ marker.indent > $0 + 1 }) ?? true {
                    indentStack.append(marker.indent)
                }
                let offset = min(marker.contentOffset, line.count)
                let content = line.dropFirst(offset)
                let text = content.trimmingCharacters(in: .whitespaces)
                // A fence opened on the marker line ("1. ```bash") is the
                // item's first child block, not its text.
                let opensFence = fenceOpening(text) != nil
                // Pictures named on the item's lines are drawn under its text.
                let (itemText, images) = opensFence ? ("", []) : takingImageTokens(from: text)
                items.append(MarkdownListItem(
                    depth: max(indentStack.count - 1, 0),
                    marker: marker.marker,
                    text: itemText,
                    children: images.map(MarkdownBlock.image)
                ))
                continuationIndent = marker.indent + 2
                if opensFence {
                    // Kept at its own column so the fence and its body lines
                    // lose the same indent.
                    let padding = content.prefix(while: { $0 == " " || $0 == "\t" }).count
                    let column = marker.indent - indentCharacterCount(line) + offset + padding
                    appendContinuation(String(repeating: " ", count: column) + text, trimmed: text)
                }
                index += 1
                continue
            }

            if trimmed.isEmpty {
                // A blank line ends the list unless the next non-blank line is
                // indented (item continuation) or another list item.
                var lookahead = index + 1
                while lookahead < lines.count,
                      lines[lookahead].trimmingCharacters(in: .whitespaces).isEmpty {
                    lookahead += 1
                }
                guard lookahead < lines.count else { break }
                let next = lines[lookahead]
                let continues = openFence != nil
                    || listMarker(next) != nil
                    || leadingSpaces(next) >= max(continuationIndent, 2)
                guard continues else { break }
                appendContinuation("", trimmed: "")
                index += 1
                continue
            }

            if openFence != nil || leadingSpaces(line) >= 2 {
                appendContinuation(line, trimmed: trimmed)
                index += 1
                continue
            }

            // Lazy continuation: an unindented line directly after an item,
            // unless it starts a block of its own.
            if continuation.isEmpty, heading(trimmed) == nil, fenceOpening(trimmed) == nil,
               mathOpening(trimmed) == nil, !isRule(trimmed),
               !trimmed.hasPrefix(">"), !isTableRow(trimmed) {
                appendContinuation(line, trimmed: trimmed)
                index += 1
                continue
            }
            break
        }

        closeItem()
        return (items, index)
    }

    // MARK: Line classifiers

    private static func fenceOpening(_ trimmed: String) -> (marker: String, language: String)? {
        for character in ["`", "~"] {
            let run = trimmed.prefix(while: { String($0) == character })
            guard run.count >= 3 else { continue }
            let info = trimmed.dropFirst(run.count).trimmingCharacters(in: .whitespaces)
            // Inline ```code``` on a single line is not a fence.
            if character == "`", info.contains("`") { continue }
            let language = info.split(separator: " ").first.map(String.init) ?? ""
            return (String(run), language)
        }
        return nil
    }

    private static func isFenceClosing(_ trimmed: String, marker: String) -> Bool {
        guard let character = marker.first else { return false }
        let run = trimmed.prefix(while: { $0 == character })
        return run.count >= marker.count && run.count == trimmed.count
    }

    /// Returns the closing delimiter when the line opens a display-math block:
    /// the opener alone on its line, or with its closer on the same line. A
    /// line that only starts with the opener is prose ("$$ is the shell's PID").
    private static func mathOpening(_ trimmed: String) -> String? {
        for (opener, closer) in [("$$", "$$"), ("\\[", "\\]")] where trimmed.hasPrefix(opener) {
            let rest = trimmed.dropFirst(opener.count)
            if rest.isEmpty || rest.contains(closer) { return closer }
        }
        return nil
    }

    private static func heading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // A trailing "###" closer only counts when a space sets it off, so
        // "C#" keeps its "#".
        let closer = text.reversed().prefix(while: { $0 == "#" }).count
        let head = text.dropLast(closer)
        if closer > 0, head.isEmpty || head.last == " " || head.last == "\t" { text = String(head) }
        return (hashes.count, text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func isTableRow(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("|") && trimmed.dropFirst().contains("|")
            || (trimmed.contains(" | ") && !trimmed.hasPrefix("`"))
    }

    private static func isTableSeparator(_ trimmed: String) -> Bool {
        guard trimmed.contains("-"), trimmed.contains("|") || trimmed.contains(":") else { return false }
        let cells = tableCells(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            return !core.isEmpty && core.allSatisfy { $0 == "-" }
        }
    }

    private static func tableCells(_ trimmed: String) -> [String] {
        var body = Substring(trimmed)
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|"), !body.hasSuffix("\\|") { body = body.dropLast() }

        var cells: [String] = []
        var current = ""
        var inCode = false
        var escaped = false
        for character in body {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
                current.append(character)
            } else if character == "`" {
                inCode.toggle()
                current.append(character)
            } else if character == "|", !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells.map { $0.replacingOccurrences(of: "\\|", with: "|") }
    }

    // MARK: Images

    /// The pictures on a line that holds nothing else: search tokens and
    /// Markdown images, separated by spaces.
    private static func imageLine(_ trimmed: String) -> [MarkdownImage]? {
        guard trimmed.hasPrefix("[[img:") || trimmed.hasPrefix("![") else { return nil }
        var images: [MarkdownImage] = []
        var rest = Substring(trimmed)
        while true {
            rest = rest.drop(while: { $0 == " " || $0 == "\t" })
            if rest.isEmpty { return images }
            if let id = imageToken(at: rest) {
                images.append(.search(id: id))
                rest = rest.dropFirst(imageTokenLength)
            } else if let (image, after) = markdownImage(at: rest) {
                images.append(image)
                rest = after
            } else {
                return nil
            }
        }
    }

    private static let imageTokenLength = 20

    /// The id of a `[[img:<12 lower-case hex>]]` token starting `text`.
    private static func imageToken(at text: Substring) -> String? {
        guard text.hasPrefix("[[img:") else { return nil }
        let id = text.dropFirst(6).prefix(12)
        guard id.count == 12, id.allSatisfy({ $0.isASCII && $0.isHexDigit && !$0.isUppercase }),
              text.dropFirst(18).hasPrefix("]]") else { return nil }
        return String(id)
    }

    /// `![alt](source "title")` starting `text`, and what follows it.
    private static func markdownImage(at text: Substring) -> (MarkdownImage, Substring)? {
        guard text.hasPrefix("!["), let close = text.firstIndex(of: "]") else { return nil }
        let alt = text[text.index(text.startIndex, offsetBy: 2)..<close]
        var rest = text[text.index(after: close)...]
        guard rest.hasPrefix("(") else { return nil }
        rest = rest.dropFirst().drop(while: { $0 == " " })
        var source = ""
        if rest.hasPrefix("<") {
            guard let end = rest.firstIndex(of: ">") else { return nil }
            source = String(rest[rest.index(after: rest.startIndex)..<end])
            rest = rest[rest.index(after: end)...]
        } else {
            var nesting = 0
            while let character = rest.first, character != " " {
                if character == "(" { nesting += 1 }
                if character == ")" {
                    if nesting == 0 { break }
                    nesting -= 1
                }
                source.append(character)
                rest = rest.dropFirst()
            }
        }
        rest = rest.drop(while: { $0 == " " })
        if let quote = rest.first, quote == "\"" || quote == "'" {
            guard let end = rest.dropFirst().firstIndex(of: quote) else { return nil }
            rest = rest[rest.index(after: end)...].drop(while: { $0 == " " })
        }
        guard rest.hasPrefix(")"), !source.isEmpty else { return nil }
        return (.link(alt: String(alt), source: source), rest.dropFirst())
    }

    /// Takes the picture tokens out of a line of prose, leaving code spans
    /// alone, so they can be drawn after the paragraph.
    private static func takingImageTokens(from line: String) -> (String, [MarkdownImage]) {
        guard mayHoldImageToken(line) else { return (line, []) }
        var text = ""
        var images: [MarkdownImage] = []
        var rest = Substring(line)
        var inCode = false
        while let character = rest.first {
            if character == "`" { inCode.toggle() }
            if !inCode, let id = imageToken(at: rest) {
                images.append(.search(id: id))
                rest = rest.dropFirst(imageTokenLength)
                if text.last == " " { rest = rest.drop(while: { $0 == " " }) }
                continue
            }
            text.append(character)
            rest = rest.dropFirst()
        }
        return (text.trimmingCharacters(in: .whitespaces), images)
    }

    /// Whether `text` has a "[[" a token could start with. Run on most lines
    /// of every snapshot while a reply streams, so it only looks at bytes.
    private static func mayHoldImageToken(_ text: String) -> Bool {
        var previous: UInt8 = 0
        for byte in text.utf8 {
            if byte == UInt8(ascii: "["), previous == byte { return true }
            previous = byte
        }
        return false
    }

    // MARK: Indentation helpers

    /// Visual indent width, counting a tab as four columns.
    private static func leadingSpaces(_ line: String) -> Int {
        var width = 0
        for character in line {
            if character == " " { width += 1 }
            else if character == "\t" { width += 4 }
            else { break }
        }
        return width
    }

    private static func indentCharacterCount(_ line: String) -> Int {
        line.prefix(while: { $0 == " " || $0 == "\t" }).count
    }

    private static func dropIndent(_ line: String, upTo width: Int) -> String {
        var remaining = width
        var result = Substring(line)
        while remaining > 0, let first = result.first {
            if first == " " { remaining -= 1 }
            else if first == "\t" { remaining -= 4 }
            else { break }
            result = result.dropFirst()
        }
        return String(result)
    }
}
