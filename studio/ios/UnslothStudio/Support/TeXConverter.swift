// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A stretch of converted math drawn in one style.
struct MathRun: Equatable {
    var text: String
    /// 0 on the main line, 1 in a script, 2 in a script of a script.
    var level = 0
    /// How far the run sits above (+) or below (−) the baseline, in
    /// multiples of the body text size.
    var raise: Double = 0
    var italic = false
    var bold = false
}

/// Turns the TeX that chat replies commonly use into readable text: Greek
/// letters and operators as Unicode, `^` and `_` as raised and lowered runs,
/// fractions and roots written out on one line. Anything it does not know
/// (environments, alignment, unknown commands, unbalanced braces) makes it
/// return nil, so the caller can show the source instead of a formula that
/// is only half converted.
enum TeXConverter {
    /// Longer sources are left as TeX: they are rarely the simple formulas
    /// this conversion reads well for.
    private static let maxLength = 4000
    private static let maxDepth = 24

    static func convert(_ source: String, display: Bool) -> [MathRun]? {
        guard !source.isEmpty, source.count <= maxLength else { return nil }
        var parser = Parser(characters: Array(source), display: display)
        guard let nodes = try? parser.parseList(closing: nil) else { return nil }
        var renderer = Renderer()
        renderer.render(nodes)
        let runs = Renderer.tidy(renderer.runs)
        return runs.isEmpty ? nil : runs
    }

    // MARK: Tree

    fileprivate enum Atom {
        case letter, ordinary, binary, relation, open, close, punctuation, largeOperator, function, space
    }

    fileprivate enum Style {
        case upright, italic, bold, doubleStruck, script
    }

    fileprivate indirect enum Node {
        case symbol(String, Atom)
        /// Text-mode content: upright, spaces kept.
        case text(String)
        case group([Node], Style?)
        case scripts(Node, sub: Node?, sup: Node?)
        case fraction(Node, Node)
        case root(Node, index: Node?)
        /// A combining mark put on the last character, or on every one.
        case accent(Node, mark: String, onEach: Bool)
        case lineBreak

        var atom: Atom {
            switch self {
            case .symbol(_, let atom): return atom
            case .scripts(let base, _, _): return base.atom
            case .lineBreak: return .space
            default: return .ordinary
            }
        }
    }

    private struct Unsupported: Error {}

    // MARK: Parser

    private struct Parser {
        let characters: [Character]
        let display: Bool
        var index = 0
        var depth = 0

        init(characters: [Character], display: Bool) {
            self.characters = characters
            self.display = display
        }

        private var current: Character? { index < characters.count ? characters[index] : nil }

        /// Reads nodes up to `closing` (left for the caller), or to the end
        /// when `closing` is nil.
        mutating func parseList(closing: Character?) throws -> [Node] {
            depth += 1
            defer { depth -= 1 }
            guard depth <= TeXConverter.maxDepth else { throw Unsupported() }
            var nodes: [Node] = []
            while let character = current {
                if character == closing { return nodes }
                switch character {
                case "}":
                    throw Unsupported()
                case "^", "_":
                    index += 1
                    let argument = try parseArgument()
                    let base = nodes.popLast() ?? .group([], nil)
                    nodes.append(try attach(argument, to: base, superscript: character == "^"))
                default:
                    if let node = try parseAtom() { nodes.append(node) }
                }
            }
            if closing != nil { throw Unsupported() }
            return nodes
        }

        private func attach(_ script: Node, to base: Node, superscript: Bool) throws -> Node {
            if case .scripts(let inner, let sub, let sup) = base {
                if superscript {
                    guard sup == nil else { throw Unsupported() }
                    return .scripts(inner, sub: sub, sup: script)
                }
                guard sub == nil else { throw Unsupported() }
                return .scripts(inner, sub: script, sup: sup)
            }
            return superscript ? .scripts(base, sub: nil, sup: script) : .scripts(base, sub: script, sup: nil)
        }

        private mutating func skipSpaces() {
            while let character = current, character.isWhitespace { index += 1 }
        }

        /// A braced group, a command or a single character: what `^`, `_`
        /// and command arguments take.
        mutating func parseArgument() throws -> Node {
            skipSpaces()
            guard let character = current else { throw Unsupported() }
            switch character {
            case "{":
                index += 1
                let nodes = try parseList(closing: "}")
                index += 1
                return .group(nodes, nil)
            case "\\":
                guard let node = try parseCommand() else { throw Unsupported() }
                return node
            case "}", "^", "_", "&", "#", "$":
                throw Unsupported()
            default:
                guard let node = try parseAtom() else { throw Unsupported() }
                return node
            }
        }

        private mutating func parseAtom() throws -> Node? {
            guard let character = current else { return nil }
            if character.isWhitespace {
                index += 1
                return nil
            }
            switch character {
            case "{":
                index += 1
                let nodes = try parseList(closing: "}")
                index += 1
                return .group(nodes, nil)
            case "\\":
                return try parseCommand()
            case "&", "#", "$":
                throw Unsupported()
            case "'":
                var count = 0
                while current == "'" { count += 1; index += 1 }
                return .symbol(String(repeating: "′", count: min(count, 3)), .ordinary)
            default:
                index += 1
                return Self.atom(for: character)
            }
        }

        private static func atom(for character: Character) -> Node {
            switch character {
            case "+": return .symbol("+", .binary)
            case "-": return .symbol("−", .binary)
            case "*": return .symbol("∗", .binary)
            case "=", "<", ">", ":": return .symbol(String(character), .relation)
            case "(", "[": return .symbol(String(character), .open)
            case ")", "]": return .symbol(String(character), .close)
            case ",", ";": return .symbol(String(character), .punctuation)
            case "~": return .symbol("\u{00A0}", .space)
            default:
                if character.isASCII, character.isLetter { return .symbol(String(character), .letter) }
                if "≤≥≠≈≡∼→←⇒⇔∈∉⊂⊆⊃⊇".contains(character) { return .symbol(String(character), .relation) }
                if "×÷±∓·⋅∘∪∩".contains(character) { return .symbol(String(character), .binary) }
                return .symbol(String(character), .ordinary)
            }
        }

        // MARK: Commands

        private mutating func parseCommand() throws -> Node? {
            depth += 1
            defer { depth -= 1 }
            guard depth <= TeXConverter.maxDepth else { throw Unsupported() }
            index += 1
            guard let first = current else { throw Unsupported() }
            var name = ""
            if first.isASCII, first.isLetter {
                while let character = current, character.isASCII, character.isLetter {
                    name.append(character)
                    index += 1
                }
                if name == "operatorname", current == "*" { index += 1 }
            } else {
                index += 1
                return try symbolCommand(first)
            }

            if let symbol = TeXConverter.symbols[name] { return .symbol(symbol.text, symbol.atom) }
            if TeXConverter.functions.contains(name) { return .symbol(name, .function) }

            switch name {
            case "frac", "dfrac", "tfrac", "cfrac":
                let numerator = try parseArgument()
                return .fraction(numerator, try parseArgument())
            case "binom", "dbinom", "tbinom":
                let top = try parseArgument()
                let bottom = try parseArgument()
                return .group([.symbol("C", .ordinary), .symbol("(", .open), top, .text(", "), bottom, .symbol(")", .close)], nil)
            case "sqrt":
                skipSpaces()
                var rootIndex: Node?
                if current == "[" {
                    index += 1
                    rootIndex = .group(try parseList(closing: "]"), nil)
                    index += 1
                }
                return .root(try parseArgument(), index: rootIndex)
            case "text", "textrm", "textnormal", "textup", "textsf", "texttt", "textmd", "mbox", "hbox":
                return .text(try textArgument())
            case "textbf":
                return .group([.text(try textArgument())], .bold)
            case "textit", "textsl", "emph":
                return .group([.text(try textArgument())], .italic)
            case "operatorname":
                let word = try textArgument()
                guard !word.isEmpty, word.allSatisfy({ $0.isLetter || $0 == " " }) else { throw Unsupported() }
                return .symbol(word, .function)
            case "mathrm", "mathsf", "mathtt", "mathup":
                return .group([try parseArgument()], .upright)
            case "mathbf", "boldsymbol", "bm", "pmb":
                return .group([try parseArgument()], .bold)
            case "mathit":
                return .group([try parseArgument()], .italic)
            case "mathbb", "Bbb":
                return .group([try parseArgument()], .doubleStruck)
            case "mathcal", "mathscr":
                return .group([try parseArgument()], .script)
            case "boxed", "fbox":
                return .group([try parseArgument()], .bold)
            case "overset", "stackrel":
                let top = try parseArgument()
                return .scripts(try parseArgument(), sub: nil, sup: top)
            case "underset":
                let bottom = try parseArgument()
                return .scripts(try parseArgument(), sub: bottom, sup: nil)
            case "pmod":
                return .group([.text(" (mod "), try parseArgument(), .symbol(")", .close)], nil)
            case "not":
                guard case .symbol(let text, let atom) = try parseArgument() else { throw Unsupported() }
                return .symbol(TeXConverter.negated[text] ?? text + "\u{0338}", atom)
            case "left", "right", "middle", "big", "Big", "bigg", "Bigg",
                 "bigl", "bigr", "bigm", "Bigl", "Bigr", "Bigm", "biggl", "biggr", "Biggl", "Biggr":
                // Sizing is dropped; the delimiter that follows is drawn as
                // it is, and the empty one (".") is dropped too.
                skipSpaces()
                if current == "." { index += 1 }
                return nil
            case "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle",
                 "limits", "nolimits", "nonumber", "notag", "mathstrut", "strut", "allowbreak":
                return nil
            default:
                if let accent = TeXConverter.accents[name] {
                    return .accent(try parseArgument(), mark: accent.mark, onEach: accent.onEach)
                }
                throw Unsupported()
            }
        }

        private mutating func symbolCommand(_ character: Character) throws -> Node? {
            switch character {
            case ",": return .symbol("\u{2009}", .space)
            case ":", ">": return .symbol("\u{2005}", .space)
            case ";", " ": return .symbol(" ", .space)
            case "!": return nil
            case "\\": return display ? .lineBreak : .symbol(" ", .space)
            case "{": return .symbol("{", .open)
            case "}": return .symbol("}", .close)
            case "|": return .symbol("‖", .ordinary)
            case "%", "$", "#", "&", "_": return .symbol(String(character), .ordinary)
            default: throw Unsupported()
            }
        }

        /// The braced text of `\text{…}`: braces may nest, and only escaped
        /// characters may follow a backslash.
        private mutating func textArgument() throws -> String {
            skipSpaces()
            guard let first = current else { throw Unsupported() }
            guard first == "{" else {
                index += 1
                return String(first)
            }
            index += 1
            var text = ""
            var nesting = 0
            while let character = current {
                index += 1
                switch character {
                case "{":
                    nesting += 1
                case "}":
                    if nesting == 0 { return text }
                    nesting -= 1
                case "\\":
                    guard let escaped = current, "{}$%&#_ ".contains(escaped) else { throw Unsupported() }
                    text.append(escaped)
                    index += 1
                case "$":
                    throw Unsupported()
                default:
                    text.append(character)
                }
            }
            throw Unsupported()
        }
    }

    // MARK: Renderer

    private struct Renderer {
        var runs: [MathRun] = []
        private var level = 0
        private var raise = 0.0
        private var style: Style?
        private var bold = false

        mutating func render(_ nodes: [Node]) {
            var previous: Atom?
            for (position, node) in nodes.enumerated() {
                let next = position + 1 < nodes.count ? nodes[position + 1].atom : nil
                render(node, after: previous)
                // A function or large operator keeps a little room before
                // its argument, as TeX does ("sin x", "∑ aᵢ"), and so does a
                // comma before what follows it.
                if let next, node.atom == .function || node.atom == .largeOperator,
                   [.letter, .ordinary, .function, .largeOperator].contains(next) {
                    append("\u{2009}")
                } else if next != nil, level == 0, node.atom == .punctuation {
                    append("\u{2009}")
                }
                previous = node.atom == .space ? previous : node.atom
                if case .lineBreak = node { previous = nil }
            }
        }

        private mutating func render(_ node: Node, after previous: Atom?) {
            switch node {
            case .symbol(let text, let atom):
                switch atom {
                case .binary:
                    let unary = previous.map { [.binary, .relation, .open, .punctuation, .largeOperator].contains($0) } ?? true
                    append(level == 0 && !unary ? " \(text) " : text)
                case .relation:
                    append(level == 0 ? " \(text) " : text)
                case .letter:
                    append(mapped(text), italic: style == nil || style == .italic)
                default:
                    append(text, italic: style == .italic && atom != .function)
                }
            case .text(let text):
                append(text, italic: style == .italic)
            case .group(let nodes, let groupStyle):
                let saved = (style, bold)
                if let groupStyle {
                    if groupStyle == .bold { bold = true }
                    style = groupStyle == .bold ? .upright : groupStyle
                }
                render(nodes)
                (style, bold) = saved
            case .scripts(let base, let sub, let sup):
                render(base, after: previous)
                if sub == nil, let sup, Self.isDegree(sup) {
                    append("°")
                    return
                }
                if let sub { renderScript(sub, superscript: false) }
                if let sup { renderScript(sup, superscript: true) }
            case .fraction(let numerator, let denominator):
                renderWrapped(numerator, parenthesised: !Self.isSimple(numerator))
                append("/")
                renderWrapped(denominator, parenthesised: !Self.isSimple(denominator))
            case .root(let radicand, let index):
                if let index { renderScript(index, superscript: true) }
                append("√")
                renderWrapped(radicand, parenthesised: !Self.isSimple(radicand))
            case .accent(let base, let mark, let onEach):
                let start = runs.count
                render(base, after: previous)
                addMark(mark, onEach: onEach, from: start)
            case .lineBreak:
                append("\n")
            }
        }

        private mutating func renderWrapped(_ node: Node, parenthesised: Bool) {
            if parenthesised { append("(") }
            render(node, after: nil)
            if parenthesised { append(")") }
        }

        private mutating func renderScript(_ node: Node, superscript: Bool) {
            let saved = (level, raise)
            let step = level == 0 ? (up: 0.36, down: 0.2) : (up: 0.24, down: 0.14)
            raise += superscript ? step.up : -step.down
            level = min(level + 1, 2)
            render(node, after: nil)
            (level, raise) = saved
        }

        private mutating func addMark(_ mark: String, onEach: Bool, from start: Int) {
            guard start < runs.count else { return }
            if onEach {
                for position in start..<runs.count {
                    runs[position].text = runs[position].text.map { $0.isWhitespace ? String($0) : String($0) + mark }.joined()
                }
            } else if let last = runs[start...].lastIndex(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
                var text = runs[last].text
                let trailing = text.reversed().prefix(while: \.isWhitespace).count
                text.insert(contentsOf: mark, at: text.index(text.endIndex, offsetBy: -trailing))
                runs[last].text = text
            }
        }

        private mutating func append(_ text: String, italic: Bool = false) {
            guard !text.isEmpty else { return }
            runs.append(MathRun(text: text, level: level, raise: raise, italic: italic && !bold, bold: bold))
        }

        /// Letters in `\mathbb` and `\mathcal`, where Unicode has them.
        private func mapped(_ letter: String) -> String {
            guard let style, let scalar = letter.unicodeScalars.first else { return letter }
            let value = scalar.value
            switch style {
            case .doubleStruck:
                if let special = TeXConverter.doubleStruck[letter] { return special }
                if (65...90).contains(value) { return Self.character(0x1D538 + value - 65) ?? letter }
                if (97...122).contains(value) { return Self.character(0x1D552 + value - 97) ?? letter }
            case .script:
                if let special = TeXConverter.scriptCapitals[letter] { return special }
                if (65...90).contains(value) { return Self.character(0x1D49C + value - 65) ?? letter }
            default:
                break
            }
            return letter
        }

        private static func character(_ value: UInt32) -> String? {
            UnicodeScalar(value).map { String(Character($0)) }
        }

        private static func isDegree(_ node: Node) -> Bool {
            switch node {
            case .symbol(let text, _): return text == "∘"
            case .group(let nodes, nil): return nodes.count == 1 && isDegree(nodes[0])
            default: return false
            }
        }

        /// Whether a fraction part or root reads unambiguously without
        /// parentheses: a number, a letter or a few of them, with scripts.
        private static func isSimple(_ node: Node) -> Bool {
            switch node {
            case .symbol(_, let atom):
                return atom == .letter || atom == .ordinary
            case .scripts(let base, _, _), .accent(let base, _, _):
                return isSimple(base)
            case .group(let nodes, _):
                return nodes.allSatisfy(isSimple)
            case .text(let text):
                return !text.contains(" ")
            default:
                return false
            }
        }

        /// Joins runs of the same style and drops space at the start and
        /// end of each line.
        static func tidy(_ runs: [MathRun]) -> [MathRun] {
            var merged: [MathRun] = []
            for run in runs {
                if var last = merged.last, last.level == run.level, last.raise == run.raise,
                   last.italic == run.italic, last.bold == run.bold {
                    last.text += run.text
                    merged[merged.count - 1] = last
                } else {
                    merged.append(run)
                }
            }
            for position in merged.indices where merged[position].text.contains("\n") {
                let lines = merged[position].text.split(separator: "\n", omittingEmptySubsequences: false)
                merged[position].text = lines.enumerated().map { offset, line in
                    var line = line
                    if offset > 0 { line = line.drop(while: \.isWhitespace) }
                    if offset < lines.count - 1 { line = droppingTrailingWhitespace(line) }
                    return String(line)
                }.joined(separator: "\n")
            }
            while let first = merged.first, first.text.allSatisfy(\.isWhitespace) { merged.removeFirst() }
            while let last = merged.last, last.text.allSatisfy(\.isWhitespace) { merged.removeLast() }
            if !merged.isEmpty {
                merged[0].text = String(merged[0].text.drop(while: \.isWhitespace))
                merged[merged.count - 1].text = String(droppingTrailingWhitespace(Substring(merged[merged.count - 1].text)))
            }
            return merged
        }

        private static func droppingTrailingWhitespace(_ text: Substring) -> Substring {
            guard let last = text.lastIndex(where: { !$0.isWhitespace }) else { return text[text.startIndex..<text.startIndex] }
            return text[...last]
        }
    }

    // MARK: Tables

    private static let symbols: [String: (text: String, atom: Atom)] = {
        var table: [String: (text: String, atom: Atom)] = [:]
        func add(_ atom: Atom, _ pairs: [(String, String)]) {
            for (name, text) in pairs { table[name] = (text, atom) }
        }
        add(.ordinary, [
            ("alpha", "α"), ("beta", "β"), ("gamma", "γ"), ("delta", "δ"), ("epsilon", "ϵ"), ("varepsilon", "ε"),
            ("zeta", "ζ"), ("eta", "η"), ("theta", "θ"), ("vartheta", "ϑ"), ("iota", "ι"), ("kappa", "κ"),
            ("lambda", "λ"), ("mu", "μ"), ("nu", "ν"), ("xi", "ξ"), ("omicron", "ο"), ("pi", "π"), ("varpi", "ϖ"),
            ("rho", "ρ"), ("varrho", "ϱ"), ("sigma", "σ"), ("varsigma", "ς"), ("tau", "τ"), ("upsilon", "υ"),
            ("phi", "ϕ"), ("varphi", "φ"), ("chi", "χ"), ("psi", "ψ"), ("omega", "ω"),
            ("Gamma", "Γ"), ("Delta", "Δ"), ("Theta", "Θ"), ("Lambda", "Λ"), ("Xi", "Ξ"), ("Pi", "Π"),
            ("Sigma", "Σ"), ("Upsilon", "Υ"), ("Phi", "Φ"), ("Psi", "Ψ"), ("Omega", "Ω"),
            ("infty", "∞"), ("partial", "∂"), ("nabla", "∇"), ("emptyset", "∅"), ("varnothing", "∅"),
            ("forall", "∀"), ("exists", "∃"), ("nexists", "∄"), ("neg", "¬"), ("lnot", "¬"), ("hbar", "ℏ"),
            ("ell", "ℓ"), ("Re", "ℜ"), ("Im", "ℑ"), ("aleph", "ℵ"), ("angle", "∠"), ("triangle", "△"),
            ("prime", "′"), ("degree", "°"), ("dots", "…"), ("ldots", "…"), ("dotsc", "…"), ("dotsb", "⋯"),
            ("cdots", "⋯"), ("vdots", "⋮"), ("ddots", "⋱"), ("top", "⊤"), ("bot", "⊥"), ("checkmark", "✓"),
            ("dagger", "†"), ("ddagger", "‡"), ("vert", "|"), ("Vert", "‖"), ("backslash", "\\"),
            ("colon", ":"), ("surd", "√"), ("square", "□"), ("blacksquare", "■"), ("diamond", "⋄"),
        ])
        add(.open, [("langle", "⟨"), ("lfloor", "⌊"), ("lceil", "⌈"), ("lbrace", "{"), ("lvert", "|"), ("lVert", "‖")])
        add(.close, [("rangle", "⟩"), ("rfloor", "⌋"), ("rceil", "⌉"), ("rbrace", "}"), ("rvert", "|"), ("rVert", "‖")])
        add(.binary, [
            ("times", "×"), ("cdot", "·"), ("div", "÷"), ("pm", "±"), ("mp", "∓"), ("ast", "∗"), ("star", "⋆"),
            ("circ", "∘"), ("bullet", "•"), ("cup", "∪"), ("cap", "∩"), ("setminus", "∖"), ("wedge", "∧"),
            ("land", "∧"), ("vee", "∨"), ("lor", "∨"), ("oplus", "⊕"), ("ominus", "⊖"), ("otimes", "⊗"),
            ("odot", "⊙"), ("bmod", "mod"), ("mod", "mod"),
        ])
        add(.relation, [
            ("le", "≤"), ("leq", "≤"), ("ge", "≥"), ("geq", "≥"), ("leqslant", "⩽"), ("geqslant", "⩾"),
            ("ne", "≠"), ("neq", "≠"), ("approx", "≈"), ("equiv", "≡"), ("sim", "∼"), ("simeq", "≃"),
            ("cong", "≅"), ("propto", "∝"), ("to", "→"), ("rightarrow", "→"), ("gets", "←"), ("leftarrow", "←"),
            ("leftrightarrow", "↔"), ("Rightarrow", "⇒"), ("Leftarrow", "⇐"), ("Leftrightarrow", "⇔"),
            ("implies", "⟹"), ("impliedby", "⟸"), ("iff", "⟺"), ("mapsto", "↦"), ("longrightarrow", "⟶"),
            ("longleftarrow", "⟵"), ("Longrightarrow", "⟹"), ("Longleftarrow", "⟸"), ("Longleftrightarrow", "⟺"),
            ("uparrow", "↑"), ("downarrow", "↓"), ("Uparrow", "⇑"), ("Downarrow", "⇓"), ("hookrightarrow", "↪"),
            ("rightleftharpoons", "⇌"), ("in", "∈"), ("notin", "∉"), ("ni", "∋"), ("subset", "⊂"),
            ("subseteq", "⊆"), ("subsetneq", "⊊"), ("supset", "⊃"), ("supseteq", "⊇"), ("ll", "≪"), ("gg", "≫"),
            ("perp", "⊥"), ("parallel", "∥"), ("mid", "∣"), ("nmid", "∤"), ("models", "⊨"), ("vdash", "⊢"),
            ("prec", "≺"), ("succ", "≻"), ("preceq", "⪯"), ("succeq", "⪰"), ("lesssim", "≲"), ("gtrsim", "≳"),
            ("coloneqq", "≔"), ("doteq", "≐"), ("asymp", "≍"), ("therefore", "∴"), ("because", "∵"),
        ])
        add(.largeOperator, [
            ("sum", "∑"), ("prod", "∏"), ("coprod", "∐"), ("int", "∫"), ("iint", "∬"), ("iiint", "∭"),
            ("oint", "∮"), ("bigcup", "⋃"), ("bigcap", "⋂"), ("bigoplus", "⨁"), ("bigotimes", "⨂"),
            ("bigvee", "⋁"), ("bigwedge", "⋀"),
        ])
        add(.space, [("quad", "\u{2003}"), ("qquad", "\u{2003}\u{2003}"), ("enspace", "\u{2002}"), ("thinspace", "\u{2009}")])
        return table
    }()

    private static let functions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "coth",
        "log", "ln", "lg", "exp", "lim", "liminf", "limsup", "max", "min", "sup", "inf", "det", "gcd", "arg",
        "deg", "dim", "ker", "hom", "Pr",
    ]

    private static let accents: [String: (mark: String, onEach: Bool)] = [
        "hat": ("\u{0302}", false), "widehat": ("\u{0302}", false), "bar": ("\u{0304}", false),
        "overline": ("\u{0305}", true), "underline": ("\u{0332}", true), "vec": ("\u{20D7}", false),
        "overrightarrow": ("\u{20D7}", false), "dot": ("\u{0307}", false), "ddot": ("\u{0308}", false),
        "tilde": ("\u{0303}", false), "widetilde": ("\u{0303}", false), "check": ("\u{030C}", false),
        "breve": ("\u{0306}", false), "acute": ("\u{0301}", false), "grave": ("\u{0300}", false),
    ]

    private static let negated: [String: String] = [
        "=": "≠", "∈": "∉", "≡": "≢", "⊂": "⊄", "⊆": "⊈", "∼": "≁", "≈": "≉", "<": "≮", ">": "≯",
        "≤": "≰", "≥": "≱", "∣": "∤", "∃": "∄",
    ]

    private static let doubleStruck: [String: String] = [
        "C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "Z": "ℤ",
    ]

    private static let scriptCapitals: [String: String] = [
        "B": "ℬ", "E": "ℰ", "F": "ℱ", "H": "ℋ", "I": "ℐ", "L": "ℒ", "M": "ℳ", "R": "ℛ",
    ]
}
