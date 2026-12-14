// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A character-chat reply is shown under its speaker's name, so the
/// "Name:" a model often starts it with is hidden, as in the web app.
/// Copy and Share still take the text the model wrote, as there.
extension ChatMessage {
    /// The answer as the transcript shows it under `speaker` (see
    /// `ChatStore.speakerName(of:)`): text parts joined, each without the
    /// speaker's name in front. Find in chat, Select text and Read aloud
    /// take this.
    func displayText(speaker: String?) -> String {
        guard let speaker else { return text }
        return parts.compactMap { part -> String? in
            if case .text(let value) = part { return Self.strippingSpeakerPrefix(value, name: speaker) }
            return nil
        }.joined(separator: "\n\n")
    }

    /// `text` without a leading "Name:", "**Name:**" or "## Name" for the
    /// full or the short name: the web app's `stripSpeakerPrefix`.
    static func strippingSpeakerPrefix(_ text: String, name: String) -> String {
        let full = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !full.isEmpty else { return text }
        let names = Set([full, shortName(full)])
            .filter { !$0.isEmpty }
            .sorted { $0.utf16.count > $1.utf16.count }
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        let range = NSRange(text.startIndex..., in: text)
        func match(_ pattern: String) -> NSTextCheckingResult? {
            try? NSRegularExpression(pattern: pattern, options: .caseInsensitive).firstMatch(in: text, range: range)
        }
        if let heading = match(#"^\s*#{1,6}[ \t]*(?:\*\*)?(?:"# + names + #")(?:\*\*)?[ \t]*:?[ \t]*\n+"#),
           let end = Range(heading.range, in: text)?.upperBound {
            return String(text[end...])
        }
        guard let label = match(#"^\s*(["“]?)(?:\*\*)?(?:"# + names + #")(?:\*\*)?\s*:(?:\*\*)?\s*"#),
              let end = Range(label.range, in: text)?.upperBound else { return text }
        let body = String(text[end...])
        // A quote opened before the name belongs to the line unless the line opens its own.
        let quote = Range(label.range(at: 1), in: text).map { String(text[$0]) } ?? ""
        return !quote.isEmpty && !body.hasPrefix("\"") && !body.hasPrefix("“") ? quote + body : body
    }

    /// What a character is called in passing: the first word of the name
    /// that is not a title ("Captain Mira Vale" is "Mira").
    private static func shortName(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        let word = words.first { !titles.contains($0.lowercased().replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)) }
            ?? words.first ?? ""
        return word.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : word
    }

    private static let titles: Set<String> = [
        "captain", "capt", "inspector", "detective", "professor", "prof", "doctor", "dr", "sir", "lady", "lord",
        "dame", "mr", "mrs", "ms", "miss", "mx", "king", "queen", "prince", "princess", "commander", "general",
        "lieutenant", "lt", "sergeant", "sgt", "officer", "agent", "father", "sister", "brother", "master", "madam",
    ]
}
