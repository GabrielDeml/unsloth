// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVFoundation
import Foundation
import NaturalLanguage

/// What a reply sounds like when read aloud: the words it shows, without
/// Markdown markup, code, math, picture tokens or audio, and the voice to read
/// them in.
enum ReplySpeech {
    /// The reply's prose, one block per line. Headings, list items and table
    /// rows end with a full stop so the voice pauses where the eye would.
    static func plainText(_ markdown: String) -> String {
        var lines: [String] = []
        func add(_ blocks: [MarkdownBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let text):
                    lines.append(inline(text))
                case .heading(_, let text):
                    lines.append(sentence(inline(text)))
                case .quote(let inner):
                    add(inner)
                case .list(let items):
                    for item in items {
                        lines.append(sentence(inline(item.text)))
                        add(item.children)
                    }
                case .table(let header, let rows):
                    for row in [header] + rows {
                        let cells = row.map(inline).filter { !$0.isEmpty }
                        if !cells.isEmpty { lines.append(sentence(cells.joined(separator: ", "))) }
                    }
                case .code, .math, .rule, .image:
                    continue
                }
            }
        }
        add(MarkdownParser.parse(ToolEnvelope.removingImageTokens(from: AudioPlayerTag.removing(from: markdown))))
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Inline Markdown as the characters it shows: link text, not its
    /// address; no emphasis marks. Emoji are dropped, as voices read their
    /// names aloud.
    private static func inline(_ source: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        // Formulas are left out: their place-holders are private-use
        // characters, as are the markers of HTML tags.
        let source = InlineHTML.prepare(InlineMath.prepare(source).text)
        let shown = (try? AttributedString(markdown: source, options: options)).map { String($0.characters) } ?? source
        let words = shown.filter { !isPictureEmoji($0) && $0.unicodeScalars.first?.properties.generalCategory != .privateUse }
        return words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Emoji drawn as pictures; digits, "#" and "*" also count as emoji in
    /// Unicode and stay.
    private static func isPictureEmoji(_ character: Character) -> Bool {
        guard let first = character.unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation
            || (first.properties.isEmoji && character.unicodeScalars.contains("\u{FE0F}") && !first.isASCII)
    }

    private static func sentence(_ text: String) -> String {
        guard let last = text.last, !".!?:;,…".contains(last) else { return text }
        return text + "."
    }

    /// The text's language as a BCP 47 code, when it can be told with fair
    /// confidence.
    static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(2_000)))
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= 0.5, language != .undetermined else { return nil }
        return language.rawValue
    }

    /// A voice for `language`: the one chosen for it in Read aloud settings,
    /// else the device's own when it speaks that language, else the best
    /// installed one. Nil leaves the choice to the system.
    static func voice(for language: String?) -> AVSpeechSynthesisVoice? {
        // Text in no known language is read in the device's.
        if let chosen = ReadAloudSettings.voice(for: language ?? AVSpeechSynthesisVoice.currentLanguageCode()) {
            return chosen
        }
        guard let language else { return nil }
        let wanted = base(language)
        let current = AVSpeechSynthesisVoice.currentLanguageCode()
        if base(current) == wanted { return AVSpeechSynthesisVoice(language: current) }
        let preferredRegions = Set(Locale.preferredLanguages.filter { base($0) == wanted })
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { base($0.language) == wanted && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .max { rank($0, preferredRegions) < rank($1, preferredRegions) }
    }

    private static func rank(_ voice: AVSpeechSynthesisVoice, _ preferred: Set<String>) -> Int {
        voice.quality.rawValue * 2 + (preferred.contains(voice.language) ? 1 : 0)
    }

    /// "en" of "en-US", "zh" of "zh-Hans".
    static func base(_ code: String) -> String {
        String(code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "").lowercased()
    }
}
