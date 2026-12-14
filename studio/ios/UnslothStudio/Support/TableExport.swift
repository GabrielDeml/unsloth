// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A reply's table as plain text, for copying and sharing. Follows the web
/// app's table copy and download (Streamdown's `extractTableDataFromElement`,
/// `tableDataToCSV` and `tableDataToMarkdown`): each cell is the text it
/// shows, trimmed, so links, emphasis and code marks are dropped from both
/// formats. The HTML tags a reply may use are dropped too, leaving their
/// text (a footnote reference is its plain number), and `<br>` is a line
/// break.
struct TableExport: Equatable {
    var headers: [String]
    var rows: [[String]]

    init(headers: [String], rows: [[String]]) {
        self.headers = headers
        self.rows = rows
    }

    /// From the parser's cells, which still hold inline Markdown.
    init(markdownHeader header: [String], rows: [[String]]) {
        headers = header.map(Self.plainText)
        self.rows = rows.map { $0.map(Self.plainText) }
    }

    // MARK: Cell text

    private static let inlineOptions = AttributedString.MarkdownParsingOptions(
        allowsExtendedAttributes: false,
        interpretedSyntax: .inlineOnlyPreservingWhitespace,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    /// The text a cell shows. A formula is kept as its TeX between `$`
    /// signs: the drawn version loses its raised and lowered parts as text.
    static func plainText(_ cell: String) -> String {
        let prepared = InlineMath.prepare(cell)
        let source = InlineHTML.prepare(prepared.text)
        var text = (try? AttributedString(markdown: source, options: inlineOptions))
            .map { InlineHTML.removingMarkers(from: String($0.characters)) } ?? cell
        for (index, tex) in prepared.math.enumerated() {
            text = text.replacingOccurrences(of: String(InlineMath.placeholder(index)), with: "$\(tex)$")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: CSV

    /// One line per row, the header first. A field holding a quote, comma
    /// or line break is quoted, with its quotes doubled.
    var csv: String {
        var lines: [String] = []
        if !headers.isEmpty { lines.append(headers.map(Self.csvField).joined(separator: ",")) }
        for row in rows { lines.append(row.map(Self.csvField).joined(separator: ",")) }
        return lines.joined(separator: "\n")
    }

    static func csvField(_ value: String) -> String {
        var needsQuotes = false
        for scalar in value.unicodeScalars {
            if scalar == "\"" {
                return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            if scalar == "," || scalar == "\n" { needsQuotes = true }
        }
        return needsQuotes ? "\"\(value)\"" : value
    }

    // MARK: Markdown

    /// A GFM table with a `---` rule under the header. Short rows are
    /// padded with empty cells; nothing comes out for a table with no header.
    var markdown: String {
        guard !headers.isEmpty else { return "" }
        var lines = [Self.markdownRow(headers.map(Self.markdownCell))]
        lines.append(Self.markdownRow(Array(repeating: "---", count: headers.count)))
        for row in rows {
            var cells = row.map(Self.markdownCell)
            if cells.count < headers.count {
                cells += Array(repeating: "", count: headers.count - cells.count)
            }
            lines.append(Self.markdownRow(cells))
        }
        return lines.joined(separator: "\n")
    }

    private static func markdownRow(_ cells: [String]) -> String {
        "| \(cells.joined(separator: " | ")) |"
    }

    /// Backslashes and pipes are escaped, so a cell cannot end early, and
    /// line breaks become spaces, so a row stays on one line.
    static func markdownCell(_ value: String) -> String {
        let value = value.contains("\n")
            ? value.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            : value
        guard value.unicodeScalars.contains(where: { $0 == "\\" || $0 == "|" }) else { return value }
        var result = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            if scalar == "\\" || scalar == "|" { result.append("\\") }
            result.append(scalar)
        }
        return String(result)
    }
}
