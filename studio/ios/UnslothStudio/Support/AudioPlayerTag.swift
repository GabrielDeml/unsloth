// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The web app saves an audio model's spoken reply in the reply's text as
/// `<audio-player src="data:audio/wav;base64,…" />`. The tag can be hundreds
/// of KB long, so it is found with a plain scan and never reaches the
/// Markdown parser.
enum AudioPlayerTag {
    enum Piece: Equatable {
        case text(String)
        /// A `data:audio/…` URL.
        case audio(String)
    }

    private static let opening = "<audio-player"

    /// The text around each tag, and each tag's audio, in order; `nil` when
    /// the text holds no tag. Text that is only whitespace is left out.
    static func pieces(of text: String) -> [Piece]? {
        guard text.contains(opening) else { return nil }
        var pieces: [Piece] = []
        var textStart = text.startIndex
        var searchFrom = text.startIndex
        while let tag = text[searchFrom...].firstRange(of: opening) {
            guard let match = audio(in: text, from: tag.upperBound) else {
                searchFrom = tag.upperBound
                continue
            }
            let before = text[textStart..<tag.lowerBound]
            if !before.allSatisfy(\.isWhitespace) { pieces.append(.text(String(before))) }
            pieces.append(.audio(match.source))
            textStart = match.end
            searchFrom = match.end
        }
        guard textStart != text.startIndex else { return nil }
        let after = text[textStart...]
        if !after.allSatisfy(\.isWhitespace) { pieces.append(.text(String(after))) }
        return pieces
    }

    /// The text with each tag replaced by `placeholder`, or dropped when it
    /// is empty.
    static func removing(from text: String, placeholder: String = "") -> String {
        guard let pieces = pieces(of: text) else { return text }
        return pieces.compactMap { piece -> String? in
            switch piece {
            case .text(let value): return value.trimmingCharacters(in: .whitespacesAndNewlines)
            case .audio: return placeholder.isEmpty ? nil : placeholder
            }
        }.joined(separator: "\n\n")
    }

    /// Reads ` src="data:audio/…" />` after the tag's name: the audio URL
    /// and where the tag ends.
    private static func audio(in text: String, from start: String.Index) -> (source: String, end: String.Index)? {
        let bytes = text.utf8
        var index = start
        func skipSpaces() {
            while index < bytes.endIndex, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
                index = bytes.index(after: index)
            }
        }
        skipSpaces()
        let attribute = #"src=""#
        guard index > start, bytes[index...].starts(with: attribute.utf8) else { return nil }
        index = bytes.index(index, offsetBy: attribute.utf8.count)
        guard let close = bytes[index...].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        let source = String(text[index..<close])
        guard source.hasPrefix("data:audio/") else { return nil }
        index = bytes.index(after: close)
        skipSpaces()
        guard bytes[index...].starts(with: "/>".utf8) else { return nil }
        return (source, bytes.index(index, offsetBy: 2))
    }
}
