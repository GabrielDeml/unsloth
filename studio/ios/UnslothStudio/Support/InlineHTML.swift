// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// The few HTML tags models put in Markdown, which the web app renders
/// (Streamdown allows raw HTML): `<br>` becomes a line break, and `<b>`,
/// `<strong>`, `<i>`, `<em>`, `<u>`, `<sup>`, `<sub>`, `<kbd>` and `<mark>`
/// style their text. Code spans and any other tag are left as they are.
enum InlineHTML {
    private enum Tag: UInt32 {
        case bold, italic, underline, superscript, `subscript`, keyboard, mark
    }

    private static let names: [String: Tag] = [
        "b": .bold, "strong": .bold, "i": .italic, "em": .italic, "u": .underline,
        "sup": .superscript, "sub": .subscript, "kbd": .keyboard, "mark": .mark,
    ]

    /// Each tag is swapped for a private-use character before the Markdown
    /// parser runs, an even one opening and the next one closing; `apply`
    /// turns the pairs into styles.
    private static let firstMarker: UInt32 = 0xE000
    private static let markerCount = UInt32(2 * 7)

    private static func isMarker(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= firstMarker && scalar.value < firstMarker + markerCount
    }

    /// The text with `<br>` turned into a line break and the styling tags
    /// into markers. Text that already holds a marker is left alone.
    static func prepare(_ source: String) -> String {
        guard source.contains("<") else { return source }
        let scalars = Array(source.unicodeScalars)
        guard !scalars.contains(where: isMarker) else { return source }
        var output = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\\" {
                // An escape stays a pair, so `\<b>` and `` \` `` read literally.
                let end = min(index + 2, scalars.count)
                output.append(contentsOf: scalars[index..<end])
                index = end
            } else if scalar == "`" {
                let end = codeSpanEnd(scalars, from: index)
                output.append(contentsOf: scalars[index..<end])
                index = end
            } else if scalar == "<", let (replacement, end) = tag(scalars, at: index) {
                // "a<br>" at the end of a line breaks only once.
                if !(replacement == "\n" && end < scalars.count && scalars[end] == "\n") {
                    output.append(replacement)
                }
                index = end
            } else {
                output.append(scalar)
                index += 1
            }
        }
        return String(output)
    }

    /// Where the code span starting at `start` ends: after a closing run of
    /// as many backticks, or after the opening run when none closes it.
    private static func codeSpanEnd(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        func run(from position: Int) -> Int {
            var end = position
            while end < scalars.count, scalars[end] == "`" { end += 1 }
            return end - position
        }
        let length = run(from: start)
        var search = start + length
        while search < scalars.count {
            guard scalars[search] == "`" else { search += 1; continue }
            let closing = run(from: search)
            if closing == length { return search + closing }
            search += closing
        }
        return start + length
    }

    /// A known tag starting at `start`, as what replaces it and the index
    /// after it.
    private static func tag(_ scalars: [Unicode.Scalar], at start: Int) -> (Unicode.Scalar, Int)? {
        var cursor = start + 1
        let closing = cursor < scalars.count && scalars[cursor] == "/"
        if closing { cursor += 1 }
        var name = ""
        while cursor < scalars.count, name.count <= 6, scalars[cursor].isASCII,
              scalars[cursor].properties.isAlphabetic {
            name.unicodeScalars.append(scalars[cursor])
            cursor += 1
        }
        while cursor < scalars.count, scalars[cursor] == " " { cursor += 1 }
        let selfClosing = cursor < scalars.count && scalars[cursor] == "/"
        if selfClosing { cursor += 1 }
        guard cursor < scalars.count, scalars[cursor] == ">" else { return nil }
        name = name.lowercased()
        // <br>, <br/>, <br /> and </br> all break the line, as in a browser.
        if name == "br" { return ("\n", cursor + 1) }
        guard !selfClosing, let tag = names[name],
              let marker = Unicode.Scalar(firstMarker + 2 * tag.rawValue + (closing ? 1 : 0)) else { return nil }
        return (marker, cursor + 1)
    }

    /// Text from `prepare` with the markers dropped: the tags' text, unstyled.
    static func removingMarkers(from text: String) -> String {
        guard text.unicodeScalars.contains(where: isMarker) else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !isMarker($0) }))
    }

    /// Styles the text between each pair of markers and removes the
    /// markers; one left without its partner is dropped.
    static func apply(in text: inout AttributedString) {
        while let start = text.characters.firstIndex(where: { $0.unicodeScalars.first.map(isMarker) ?? false }) {
            let value = text.characters[start].unicodeScalars.first!.value - firstMarker
            let openOffset = text.characters.distance(from: text.characters.startIndex, to: start)
            let afterStart = text.characters.index(after: start)
            if value % 2 == 0, let tag = Tag(rawValue: value / 2),
               let closer = Unicode.Scalar(firstMarker + value + 1),
               let close = text.characters[afterStart...].firstIndex(where: { $0.unicodeScalars.first == closer }) {
                let closeOffset = text.characters.distance(from: text.characters.startIndex, to: close)
                style(tag, in: &text, range: afterStart..<close)
                removeCharacter(at: closeOffset, in: &text)
            }
            removeCharacter(at: openOffset, in: &text)
        }
    }

    private static func removeCharacter(at offset: Int, in text: inout AttributedString) {
        let index = text.characters.index(text.characters.startIndex, offsetBy: offset)
        text.removeSubrange(index..<text.characters.index(after: index))
    }

    private static func style(_ tag: Tag, in text: inout AttributedString, range: Range<AttributedString.Index>) {
        guard !range.isEmpty else { return }
        var container = AttributeContainer()
        switch tag {
        case .bold, .italic, .keyboard:
            // Added to the emphasis already there; a key is drawn as code.
            let added: InlinePresentationIntent = tag == .bold ? .stronglyEmphasized : tag == .italic ? .emphasized : .code
            for run in text[range].runs {
                text[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(added)
            }
            return
        case .underline:
            container.swiftUI.underlineStyle = .single
        case .superscript, .subscript:
            let size = UIFont.preferredFont(forTextStyle: .body).pointSize
            container.swiftUI.font = .caption
            container.swiftUI.baselineOffset = (size * (tag == .superscript ? 0.35 : -0.2)).rounded()
        case .mark:
            container.swiftUI.backgroundColor = Theme.primary.opacity(0.22)
        }
        text[range].mergeAttributes(container)
    }
}
