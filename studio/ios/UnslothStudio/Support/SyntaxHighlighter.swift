// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// A deliberately small, language-agnostic highlighter: comments, strings,
/// numbers and a shared keyword set. Good enough to make code scannable on a
/// phone without shipping a grammar per language.
enum SyntaxHighlighter {
    private static let keywords: Set<String> = [
        "abstract", "and", "as", "async", "await", "break", "case", "catch", "class", "const",
        "continue", "def", "default", "defer", "del", "do", "elif", "else", "enum", "except",
        "export", "extends", "extension", "false", "final", "finally", "fn", "for", "from", "func",
        "function", "global", "go", "guard", "if", "impl", "implements", "import", "in", "interface",
        "is", "lambda", "let", "match", "mod", "mut", "new", "nil", "none", "not", "null", "or",
        "override", "package", "pass", "private", "protected", "protocol", "pub", "public", "raise",
        "return", "self", "static", "struct", "super", "switch", "this", "throw", "throws", "trait",
        "true", "try", "type", "typeof", "use", "val", "var", "void", "where", "while", "with",
        "yield",
    ]

    private static let hashCommentLanguages: Set<String> = [
        "python", "py", "bash", "sh", "shell", "zsh", "ruby", "rb", "yaml", "yml", "toml", "r",
        "perl", "makefile", "dockerfile", "elixir", "nim", "julia", "powershell", "ps1", "conf",
        "ini", "",
    ]

    private static let plainLanguages: Set<String> = [
        "text", "plaintext", "txt", "markdown", "md", "output", "console", "log", "diff", "csv",
    ]

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 200
        return cache
    }()

    private final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    /// Highlighted code up to a line start the tokenizer reached between
    /// tokens. Nothing appended after that point can change it.
    private struct Prefix {
        var language = ""
        var source = ""
        var output = AttributedString()
    }

    /// Prefix of the block a reply is still appending to, kept between its
    /// snapshots.
    @MainActor private static var streamed = Prefix()

    /// `isStreaming` marks the block a reply is still appending to. Each of its
    /// snapshots only tokenizes the lines added since the previous one, and
    /// stays out of the cache, which would otherwise fill with partial copies
    /// and evict the finished blocks of the thread.
    @MainActor
    static func highlight(
        _ code: String, language: String, isStreaming: Bool = false
    ) -> AttributedString {
        let lang = language.lowercased()
        // Very large blocks: skip highlighting, layout cost dominates anyway.
        guard !plainLanguages.contains(lang), code.utf8.count < 24_000 else {
            return AttributedString(code)
        }
        if isStreaming {
            if streamed.language != lang || !code.utf8.starts(with: streamed.source.utf8) {
                streamed = Prefix(language: lang)
            }
            let added = String(decoding: code.utf8.dropFirst(streamed.source.utf8.count), as: UTF8.self)
            let tokens = tokenize(added, language: lang)
            streamed.source += tokens.stableSource
            streamed.output.append(tokens.stable)
            return streamed.output + tokens.rest
        }
        let key = "\(lang)\u{0}\(code)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let tokens = tokenize(code, language: lang)
        let result = tokens.stable + tokens.rest
        cache.setObject(Box(result), forKey: key)
        return result
    }

    /// Tokenizes `code`, which must start at a line start. `stable` covers
    /// `stableSource`, the code up to the last line start reached between
    /// tokens, and `rest` what follows it.
    private static func tokenize(
        _ code: String, language: String
    ) -> (stable: AttributedString, stableSource: String, rest: AttributedString) {
        let hashComments = hashCommentLanguages.contains(language)
        // An untagged fence may hold any language, so it takes both styles.
        let slashComments = language.isEmpty || !hashComments
        var stable = AttributedString()
        var stableEnd = 0
        var output = AttributedString()
        let scalars = Array(code)
        var index = 0
        var plain = ""

        func flushPlain() {
            guard !plain.isEmpty else { return }
            output.append(AttributedString(plain))
            plain = ""
        }

        func emit(_ text: String, _ color: Color) {
            flushPlain()
            var piece = AttributedString(text)
            piece.foregroundColor = color
            output.append(piece)
        }

        /// "#" opens a comment only at a line start or after whitespace, so
        /// "$#" and "${#arr[@]}" stay code. An untagged fence may be C or CSS,
        /// so there a space, "!" or another "#" must follow: "# note" and
        /// "#!/bin/sh", but not "#include" or "#fff".
        func opensHashComment(at index: Int) -> Bool {
            guard hashComments, index == 0 || scalars[index - 1].isWhitespace else { return false }
            guard language.isEmpty, index + 1 < scalars.count else { return true }
            let following = scalars[index + 1]
            return following.isWhitespace || following == "#" || following == "!"
        }

        while index < scalars.count {
            // At a line start between tokens, the output so far is final.
            if index > 0, scalars[index - 1] == "\n" {
                flushPlain()
                stable.append(output)
                output = AttributedString()
                stableEnd = index
            }

            let character = scalars[index]
            let next: Character? = index + 1 < scalars.count ? scalars[index + 1] : nil

            // Line comments. "//" after a colon is the middle of a URL.
            let opensSlashComment = slashComments && character == "/" && next == "/"
                && (index == 0 || scalars[index - 1] != ":")
            if opensSlashComment || (character == "#" && opensHashComment(at: index)) {
                var end = index
                while end < scalars.count, scalars[end] != "\n" { end += 1 }
                emit(String(scalars[index..<end]), Theme.syntaxComment)
                index = end
                continue
            }

            // Block comments
            if slashComments, character == "/", next == "*" {
                var end = index + 2
                while end < scalars.count, !(scalars[end] == "/" && scalars[end - 1] == "*") { end += 1 }
                end = min(end + 1, scalars.count)
                emit(String(scalars[index..<end]), Theme.syntaxComment)
                index = end
                continue
            }

            // Strings
            if character == "\"" || character == "'" || character == "`" {
                var end = index + 1
                while end < scalars.count, scalars[end] != character {
                    if scalars[end] == "\\" { end += 1 }
                    if end < scalars.count, scalars[end] == "\n", character != "`" { break }
                    end += 1
                }
                end = min(end + 1, scalars.count)
                emit(String(scalars[index..<end]), Theme.syntaxString)
                index = end
                continue
            }

            // Numbers
            if character.isNumber, character.isASCII,
               index == 0 || !(scalars[index - 1].isLetter || scalars[index - 1] == "_") {
                var end = index
                while end < scalars.count,
                      scalars[end].isHexDigit || scalars[end] == "." || scalars[end] == "_"
                        || scalars[end] == "x" {
                    end += 1
                }
                emit(String(scalars[index..<end]), Theme.syntaxNumber)
                index = end
                continue
            }

            // Identifiers / keywords
            if character.isLetter || character == "_" {
                var end = index
                while end < scalars.count,
                      scalars[end].isLetter || scalars[end].isNumber || scalars[end] == "_" {
                    end += 1
                }
                let word = String(scalars[index..<end])
                if keywords.contains(word.lowercased()), word == word.lowercased() || word == "True"
                    || word == "False" || word == "None" {
                    emit(word, Theme.syntaxKeyword)
                } else if end < scalars.count, scalars[end] == "(" {
                    emit(word, Theme.syntaxFunction)
                } else {
                    plain += word
                }
                index = end
                continue
            }

            plain.append(character)
            index += 1
        }

        flushPlain()
        return (stable, String(scalars[..<stableEnd]), output)
    }
}

enum Haptics {
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
