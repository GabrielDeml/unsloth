// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Finds the math in a run of inline Markdown before the Markdown parser
/// sees it, which would otherwise eat its backslashes and read `_` as
/// italics. Each formula is swapped for a placeholder character the
/// renderer puts the drawn formula back in for. Follows the web app's
/// delimiter rules (`studio/frontend/src/lib/latex.ts`): `\(…\)`, `\[…\]`,
/// `$$…$$` and `$…$`, where a `$` before a number is a price unless what it
/// closes on looks like math, and `$NAME … $word` reads as prose.
enum InlineMath {
    /// The placeholder for the formula at `index`.
    static func placeholder(_ index: Int) -> Character {
        Character(UnicodeScalar(firstPlaceholder + UInt32(index))!)
    }

    private static let firstPlaceholder: UInt32 = 0xF0000
    private static let maxFormulas = 4096
    /// Bounds the search for a bracket closer, so an opener left open while
    /// a reply streams does not rescan the rest of the paragraph each time.
    private static let maxBracketBody = 4096

    /// The text with each formula replaced by a placeholder, and the formulas'
    /// TeX in order. Web search picture tokens (`[[img:…]]`) are dropped:
    /// pictures are drawn as their own blocks, never as text.
    static func prepare(_ source: String) -> (text: String, math: [String]) {
        guard source.contains("$") || source.contains("\\(") || source.contains("\\[") || source.contains("[[i")
        else { return (source, []) }
        let scalars = Array(source.unicodeScalars)
        // Text that already holds a placeholder character is left alone.
        guard !scalars.contains(where: { $0.value >= firstPlaceholder }) else { return (source, []) }
        var scanner = Scanner(scalars: scalars)
        scanner.run()
        return (String(scanner.output), scanner.math)
    }

    private struct Scanner {
        let scalars: [Unicode.Scalar]
        var output = String.UnicodeScalarView()
        var math: [String] = []
        var index = 0

        init(scalars: [Unicode.Scalar]) {
            self.scalars = scalars
        }

        private func at(_ position: Int) -> Unicode.Scalar? {
            position >= 0 && position < scalars.count ? scalars[position] : nil
        }

        mutating func run() {
            while index < scalars.count {
                switch scalars[index] {
                case "`": skipCodeSpan()
                case "\\": backslash()
                case "$": dollar()
                case "[":
                    if !dropImageToken() { copy(1) }
                case "]":
                    if at(index + 1) == "(" { copyLinkDestination() } else { copy(1) }
                default: copy(1)
                }
            }
        }

        private mutating func copy(_ count: Int) {
            let end = min(index + count, scalars.count)
            output.append(contentsOf: scalars[index..<end])
            index = end
        }

        /// Adds a formula; false when its body is empty.
        private mutating func emit(_ start: Int, _ end: Int) -> Bool {
            guard math.count < InlineMath.maxFormulas, start <= end else { return false }
            let body = String(String.UnicodeScalarView(scalars[start..<end]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return false }
            output.append(InlineMath.placeholder(math.count).unicodeScalars.first!)
            math.append(body)
            return true
        }

        /// A code span is copied as it is, so `$` inside it stays code.
        private mutating func skipCodeSpan() {
            let length = runLength(of: "`", from: index)
            var search = index + length
            while search < scalars.count {
                guard scalars[search] == "`" else { search += 1; continue }
                let closing = runLength(of: "`", from: search)
                if closing == length {
                    copy(search + closing - index)
                    return
                }
                search += closing
            }
            copy(length)
        }

        private func runLength(of scalar: Unicode.Scalar, from start: Int) -> Int {
            var end = start
            while end < scalars.count, scalars[end] == scalar { end += 1 }
            return end - start
        }

        private mutating func backslash() {
            guard let next = at(index + 1) else { copy(1); return }
            if next == "(" || next == "[" {
                let closer: Unicode.Scalar = next == "(" ? ")" : "]"
                let limit = min(scalars.count - 1, index + 2 + InlineMath.maxBracketBody)
                var search = index + 2
                while search < limit {
                    if scalars[search] == "\\", scalars[search + 1] == closer {
                        if emit(index + 2, search) {
                            index = search + 2
                            return
                        }
                        break
                    }
                    search += 1
                }
            }
            // Any other escape stays a pair, so `\\(` and `\$` are not openers.
            copy(2)
        }

        private mutating func dollar() {
            let length = runLength(of: "$", from: index)
            if length >= 2 {
                // `$$…$$` inside a line: closed by a run of the same length.
                var search = index + length
                while search < scalars.count {
                    guard scalars[search] == "$" else { search += 1; continue }
                    let closing = runLength(of: "$", from: search)
                    if closing == length {
                        if emit(index + length, search) {
                            index = search + closing
                            return
                        }
                        break
                    }
                    search += closing
                }
                copy(length)
                return
            }

            let currency = startsCurrency(at: index + 1)
            if currency, !hasCurrencyMathCloser() {
                copy(1)
                return
            }
            guard let closer = singleDollarCloser() else {
                copy(1)
                return
            }
            let bodyScalars = scalars[(index + 1)..<closer]
            if bodyScalars.contains("`") || (!currency && readsAsVariableProse(closer: closer)) {
                copy(1)
                return
            }
            if emit(index + 1, closer) {
                index = closer + 1
            } else {
                copy(1)
            }
        }

        /// The next single `$`; a `$$` run is passed over.
        private func singleDollarCloser() -> Int? {
            var search = index + 1
            while search < scalars.count {
                guard scalars[search] == "$" else { search += 1; continue }
                let run = runLength(of: "$", from: search)
                if run == 1 { return search }
                search += run
            }
            return nil
        }

        /// `$` then digits (with `,000` groups, decimals and a K/M/B suffix)
        /// then the end, a space or punctuation: a price.
        private func startsCurrency(at start: Int) -> Bool {
            guard let first = at(start), Self.isDigit(first) else { return false }
            var end = start
            while let scalar = at(end), Self.isDigit(scalar) { end += 1 }
            guard let next = at(end) else { return true }
            if Self.isLetter(next) {
                guard "KMBkmb".unicodeScalars.contains(next) else { return false }
                guard let after = at(end + 1) else { return true }
                return !Self.isLetter(after) && !Self.isDigit(after)
            }
            return true
        }

        /// Whether a `$` before a number still opens math: a closer on the
        /// same line whose body looks like math rather than another price.
        private func hasCurrencyMathCloser() -> Bool {
            let limit = min(scalars.count, index + 201)
            var search = index + 1
            while search < limit {
                let scalar = scalars[search]
                if scalar == "\n" { return false }
                guard scalar == "$", scalars[search - 1] != "\\" else { search += 1; continue }
                if at(search + 1) == "$" { search += 2; continue }
                if let next = at(search + 1), Self.isDigit(next) { search += 1; continue }
                let body = String(String.UnicodeScalarView(scalars[(index + 1)..<search]))
                if InlineMath.matches(InlineMath.bareNumber, body) { return true }
                if index >= 2, let marker = at(index - 1), marker == "*" || marker == "_",
                   at(index - 2) == marker, at(search + 1) == marker, at(search + 2) == marker {
                    return true
                }
                return InlineMath.looksLikeMath(body)
            }
            return false
        }

        /// `$HOME and $PATH`: a name after the opener and a word right after
        /// the closer, with only prose between.
        private func readsAsVariableProse(closer: Int) -> Bool {
            guard let first = at(index + 1), let second = at(index + 2) else { return false }
            let startsLikeName: Bool
            if Self.isLetter(first) {
                startsLikeName = Self.isLetter(second)
            } else if first == "_" {
                startsLikeName = Self.isWordCharacter(second)
            } else {
                startsLikeName = first == "{" && (Self.isLetter(second) || second == "_")
            }
            guard startsLikeName, let after = at(closer + 1),
                  Self.isWordCharacter(after) || after == "{" || after == "\\",
                  closer - index - 1 <= 128 else { return false }
            let body = String(String.UnicodeScalarView(scalars[(index + 1)..<closer]))
            return InlineMath.matches(InlineMath.variableProse, body)
        }

        /// Drops a `[[img:<12 hex>]]` token, or the start of one at the very
        /// end while a reply streams in.
        private mutating func dropImageToken() -> Bool {
            let prefix = Array("[[img:".unicodeScalars)
            func accepts(_ scalar: Unicode.Scalar, at position: Int) -> Bool {
                if position < prefix.count { return scalar == prefix[position] }
                if position < 18 { return Self.isLowerHex(scalar) }
                return scalar == "]"
            }
            var position = 0
            while position < 20, let scalar = at(index + position), accepts(scalar, at: position) { position += 1 }
            guard position == 20 || (index + position == scalars.count && position >= 3) else { return false }
            index += position
            return true
        }

        /// A link's `(destination)` is copied as it is, so a `$` in a URL
        /// stays part of the URL.
        private mutating func copyLinkDestination() {
            var search = index + 2
            var nesting = 0
            while search < scalars.count {
                switch scalars[search] {
                case "\n": copy(2); return
                case "\\": search += 1
                case "(": nesting += 1
                case ")":
                    if nesting == 0 {
                        copy(search + 1 - index)
                        return
                    }
                    nesting -= 1
                default: break
                }
                search += 1
            }
            copy(2)
        }

        private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }
        private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
        }
        private static func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool {
            isLetter(scalar) || isDigit(scalar) || scalar == "_"
        }
        private static func isLowerHex(_ scalar: Unicode.Scalar) -> Bool {
            isDigit(scalar) || ("a"..."f").contains(scalar)
        }
    }

    // MARK: Body tests, as the web app words them

    private static let bareNumber = regex(#"^\d+(?:,\d{3})*(?:\.\d+)?$"#)
    private static let currencyBody = regex(#"^\d+(?:,\d{3})*(?:\.\d+)?[KMBkmb]?$"#)
    private static let simpleMath = regex(
        #"^(?:\d+(?:,\d{3})*(?:\.\d+)?|[a-zA-Z])(?:\s*[=+\-<>/*]\s*(?:\d+(?:,\d{3})*(?:\.\d+)?|[a-zA-Z]))+$"#
    )
    private static let loneLetter = regex(#"(?<![a-zA-Z])[a-zA-Z](?![a-zA-Z])"#)
    private static let variableProse = regex(
        #"^(?![A-Za-z0-9_]+\s+$)(?:[A-Za-z]{2,}[A-Za-z0-9_]*|_[A-Za-z0-9_]+|\{[A-Za-z_][A-Za-z0-9_]*\})"#
            + #"[A-Za-z0-9_\s.,;:!?'"()/`|&<>=*\-\p{L}\p{M}　-〿＀-･]*"#
            + #"(?:[\s/:,.;|<>=\-　-〿＀-･]|[\p{L}--\p{ASCII}]|[\s(]["'(`])$"#
    )

    /// `$30^\circ$`, `$x$` and `$90 - x$` are math; `$5 to $10` and
    /// `$1,000$` are not.
    static func looksLikeMath(_ body: String) -> Bool {
        if body.contains(where: { "\\^_{}".contains($0) }) { return true }
        var trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, ".,;:!?-/".contains(last) { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return false }
        if matches(currencyBody, trimmed) { return false }
        if matches(simpleMath, trimmed) { return true }
        if !trimmed.contains(where: \.isWhitespace) { return true }
        guard trimmed.contains(where: { "=+-<>/*".contains($0) }) else { return false }
        return matches(loneLetter, trimmed)
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
