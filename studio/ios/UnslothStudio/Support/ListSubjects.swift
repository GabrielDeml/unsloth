// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The things a finished answer lists by name, for which pictures are looked
/// up when the model showed none. A port of the web app's
/// `extractListSubjects`, `missingListSubjects` and `imageTitleNamesSubject`
/// (search-images.ts).
///
/// It reads list items that start with a name: "1. **Name** – …",
/// "- Name: …", "- Name (…)" or a bare "- Name". It reads nothing in an
/// answer with a code fence, and skips items in code; names longer than six
/// words or shorter than two characters, with a link or a number of three
/// or more digits, or without a letter; abstract heads ("Pros", "Summary");
/// and repeats. A how-to, whose items starting with a verb ("Install …")
/// are at least as many as the names, gives none. At most five, and only
/// when there are two or more.
enum ListSubjects {
    /// The names listed in `text` that no picture in `pictures` shows yet.
    static func missing(in text: String, shown pictures: [SearchImage]) -> [String] {
        let listed = extract(from: text)
        guard !listed.isEmpty else { return [] }
        let covered = pictures.compactMap { picture -> String? in
            let subject = picture.subject?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            return subject.isEmpty ? nil : subject
        }
        return listed.filter { name in
            let key = name.lowercased()
            return !covered.contains { namesSameThing($0, key) }
        }
    }

    static func extract(from text: String) -> [String] {
        if text.contains("```") || text.contains("~~~") { return [] }
        let code = MarkdownCode.regions(in: text)
        var named: [String] = []
        var seen: Set<String> = []
        var steps = 0
        var offset = 0
        for line in (text as NSString).components(separatedBy: "\n") {
            let at = offset
            let source = line as NSString
            offset += source.length + 1
            if MarkdownCode.contains(code, at) { continue }
            guard let marker = itemMarker.firstMatch(in: line, range: NSRange(location: 0, length: source.length)) else {
                continue
            }
            let body = source.substring(from: marker.range.length) as NSString
            guard let match = itemName.firstMatch(in: body as String, range: NSRange(location: 0, length: body.length)) else {
                continue
            }
            let captured = body.substring(with: match.range(at: 1))
            let name = trailingPunctuation.stringByReplacingMatches(
                in: captured, range: NSRange(location: 0, length: (captured as NSString).length), withTemplate: ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            let words = name.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            if (name as NSString).length < 2 || words.count > 6 || matches(linkOrNumber, name) || !matches(letter, name) {
                continue
            }
            if let first = words.first, stepVerbs.contains(String(first.lowercased().filter { $0 >= "a" && $0 <= "z" })) {
                steps += 1
                continue
            }
            if abstractHeads.contains(words.joined(separator: " ").lowercased()) { continue }
            guard seen.insert(name.lowercased()).inserted else { continue }
            named.append(name)
        }
        // Proportional, so a trailing "Choose X if:" in a comparison is not a how-to.
        if steps >= named.count { return [] }
        return named.count >= 2 ? Array(named.prefix(5)) : []
    }

    /// Whether a picture found for `subject` is about it: its page title
    /// names every word of the subject (a trailing "s" may be missing).
    static func titleNamesSubject(_ subject: String?, title: String) -> Bool {
        let words = allMatches(wordPattern, in: (subject ?? "").lowercased()).filter { !fillerWords.contains($0) }
        guard !words.isEmpty else { return false }
        let title = title.lowercased()
        return words.allSatisfy { word in
            let stem = (word as NSString).length > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word
            if matches(unspacedScript, stem) { return title.range(of: stem) != nil }
            return matches(wordStart(stem), title)
        }
    }

    /// One names the other as a whole word or phrase.
    private static func namesSameThing(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (shorter, longer) = (a as NSString).length <= (b as NSString).length ? (a, b) : (b, a)
        let pattern = #"(^|[^\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: shorter) + #"([^\p{L}\p{N}]|\z)"#
        return (try? NSRegularExpression(pattern: pattern)).map { matches($0, longer) } ?? false
    }

    private static func wordStart(_ stem: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: #"(^|[^\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: stem))
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func allMatches(_ pattern: NSRegularExpression, in text: String) -> [String] {
        let source = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range) }
    }

    // Marker and body are split so whitespace runs never overlap (slow backtracking).
    private static let itemMarker = try! NSRegularExpression(pattern: #"^[ \t]*(?:[0-9]{1,2}[.)]|[-*+•])[ \t]+"#)
    private static let itemName = try! NSRegularExpression(
        pattern: #"^(?:\*\*|__)?[ \t\r]*([^\s*_\n][^*_\n]{0,58}?[^\s*_\n])(?:[ \t\r]*(?:\*\*|__))?[ \t\r]*(?::|[-–—][ \t\r]|\(|\z)"#
    )
    private static let trailingPunctuation = try! NSRegularExpression(pattern: #"[\s:.,;!?]+\z"#)
    private static let linkOrNumber = try! NSRegularExpression(pattern: #"https?:|www\.|[0-9]{3,}"#, options: [.caseInsensitive])
    private static let letter = try! NSRegularExpression(pattern: #"\p{L}"#)
    private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#)
    private static let unspacedScript = try! NSRegularExpression(
        pattern: #"[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}]"#
    )

    private static let fillerWords: Set<String> = ["a", "an", "and", "at", "for", "in", "of", "on", "or", "the", "to", "with"]

    private static let stepVerbs: Set<String> = [
        "add", "apply", "avoid", "build", "call", "change", "check", "choose", "click", "close", "configure",
        "confirm", "connect", "copy", "create", "define", "delete", "disable", "download", "enable", "ensure",
        "enter", "find", "fix", "follow", "get", "go", "import", "install", "keep", "launch", "let", "load", "log",
        "make", "mix", "move", "navigate", "open", "paste", "pick", "place", "plan", "preheat", "prepare", "press",
        "pull", "push", "put", "read", "remove", "rename", "repeat", "replace", "restart", "review", "run", "save",
        "select", "set", "sign", "start", "stop", "take", "test", "try", "turn", "type", "update", "upgrade", "use",
        "verify", "visit", "wait", "write",
    ]

    private static let abstractHeads: Set<String> = [
        "advantages", "benefits", "bottom line", "caveats", "con", "conclusion", "cons", "cost", "disadvantages",
        "drawbacks", "example", "examples", "features", "key takeaways", "limitations", "note", "notes", "option",
        "options", "overview", "performance", "price", "pro", "pros", "risks", "summary", "takeaways", "tip",
        "tips", "tldr", "tl;dr", "verdict", "warning", "why it matters",
    ]
}
