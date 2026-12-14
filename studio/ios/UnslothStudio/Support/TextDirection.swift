// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Which way a block of text reads, from its first letter, as the web app's
/// `dir="auto"` (`rehype-auto-direction.ts`): right to left when that letter
/// is Hebrew, Arabic, Persian or another right-to-left script.
enum TextDirection {
    /// Nil when the text has no letter (numbers, symbols), so the block
    /// keeps the direction around it. Code spans, HTML tags and link
    /// addresses are passed over.
    static func of(_ text: String) -> LayoutDirection? {
        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        var inCode = false
        var skipUntil: Unicode.Scalar?
        var previous: Unicode.Scalar = " "
        while index < scalars.endIndex {
            let scalar = scalars[index]
            index = scalars.index(after: index)
            defer { previous = scalar }
            if let end = skipUntil {
                if scalar == end { skipUntil = nil }
                continue
            }
            if scalar == "`" {
                inCode.toggle()
                continue
            }
            if inCode { continue }
            if scalar == "<", index < scalars.endIndex,
               scalars[index] == "/" || (scalars[index].isASCII && scalars[index].properties.isAlphabetic) {
                skipUntil = ">"
                continue
            }
            if scalar == "(", previous == "]" {
                skipUntil = ")"
                continue
            }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                return isRightToLeft(scalar) ? .rightToLeft : .leftToRight
            default:
                continue
            }
        }
        return nil
    }

    /// A list or quote reads the way its first text with a letter does.
    /// Code and math are not prose and are passed over.
    static func of(_ blocks: [MarkdownBlock]) -> LayoutDirection? {
        for block in blocks {
            let found: LayoutDirection?
            switch block {
            case .paragraph(let text), .heading(_, let text):
                found = of(text)
            case .quote(let inner):
                found = of(inner)
            case .list(let items):
                found = items.lazy.compactMap { of($0.text) ?? of($0.children) }.first
            case .table(let header, _):
                found = header.lazy.compactMap { of($0) }.first
            case .code, .math, .rule, .image:
                found = nil
            }
            if let found { return found }
        }
        return nil
    }

    private static func isRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
        default: return false
        }
    }
}

extension View {
    /// Lays the view out in `direction`, or as its surroundings do when nil.
    func textDirection(_ direction: LayoutDirection?) -> some View {
        modifier(DirectionModifier(direction: direction))
    }
}

private struct DirectionModifier: ViewModifier {
    let direction: LayoutDirection?

    @Environment(\.layoutDirection) private var surrounding

    func body(content: Content) -> some View {
        content.environment(\.layoutDirection, direction ?? surrounding)
    }
}
