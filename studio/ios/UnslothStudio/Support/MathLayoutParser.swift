// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

enum MathFace {
    case italic, upright, bold
}

/// How an environment's columns line up.
enum MathGridKind {
    /// `matrix` and its bracketed forms: centred columns.
    case matrix
    /// `cases`: value and condition, left-aligned.
    case cases
    /// `aligned` and `align`: pairs of columns meeting at each `&`.
    case aligned
    /// `gather`, and display math broken into lines with `\\`: centred lines.
    case gather
}

/// A display formula read into the pieces `MathFormulaView` lays out.
indirect enum MathNode {
    case glyph(String, TeXConverter.Atom, MathFace)
    /// Text-mode content (`\text{…}`), spaces kept.
    case text(String, MathFace)
    /// Horizontal space, in ems.
    case space(Double)
    /// A large operator (`big`) or a function name. `limits` sets its
    /// scripts above and below it in display style.
    case op(String, big: Bool, limits: Bool)
    case row([MathNode])
    /// `display` is true for `\dfrac`, false for `\tfrac`, nil for `\frac`.
    case fraction(MathNode, MathNode, rule: Bool, display: Bool?)
    case root(MathNode, index: MathNode?)
    case scripts(MathNode, sub: MathNode?, sup: MathNode?)
    /// Small content set centred over or under a base, as `\overset` does.
    case stack(MathNode, over: MathNode?, under: MathNode?)
    /// A mark such as `ˆ` or `→` set over a base.
    case accent(MathNode, String)
    case bar(MathNode, above: Bool)
    /// Delimiters drawn as tall as what they hold; "" draws none.
    case delimited(String, MathNode, String)
    case grid([[MathNode]], MathGridKind)

    /// The spacing class the node takes in a row.
    var atom: TeXConverter.Atom {
        switch self {
        case .glyph(_, let atom, _): return atom
        case .op(_, let big, _): return big ? .largeOperator : .function
        case .scripts(let base, _, _): return base.atom
        case .stack(.row(let nodes), _, _) where nodes.count == 1: return nodes[0].atom
        case .stack(let base, _, _): return base.atom
        case .space: return .space
        default: return .ordinary
        }
    }

    /// Whether the node stands taller than a line of text, so delimiters
    /// around it have to grow.
    var isTall: Bool {
        switch self {
        case .fraction, .grid, .delimited: return true
        case .op(_, let big, _): return big
        case .row(let nodes): return nodes.contains(where: \.isTall)
        case .root(let node, _), .bar(let node, _), .accent(let node, _): return node.isTall
        case .scripts(let base, let sub, let sup), .stack(let base, let sub, let sup):
            return base.isTall || sub?.isTall == true || sup?.isTall == true
        default: return false
        }
    }

    /// Whether the tree goes more than `limit` levels deep. Plain brackets
    /// paired around tall content nest without the parser going deeper.
    func nests(deeperThan limit: Int) -> Bool {
        guard limit > 0 else { return true }
        let children: [MathNode?]
        switch self {
        case .glyph, .text, .space, .op: return false
        case .row(let nodes): children = nodes
        case .fraction(let top, let bottom, _, _): children = [top, bottom]
        case .root(let node, let index): children = [node, index]
        case .scripts(let base, let sub, let sup), .stack(let base, let sub, let sup): children = [base, sub, sup]
        case .accent(let node, _), .bar(let node, _), .delimited(_, let node, _): children = [node]
        case .grid(let rows, _): children = Array(rows.joined())
        }
        return children.contains { $0?.nests(deeperThan: limit - 1) == true }
    }
}

/// Reads display TeX into a `MathNode` tree. Anything it does not know
/// (an unknown command or environment, unbalanced braces, `&` outside an
/// environment) makes it return nil, so the caller can draw the whole
/// formula as before rather than a part of it.
enum MathLayoutParser {
    private static let maxLength = 4000
    private static let maxDepth = 24

    private final class Entry {
        let node: MathNode?
        init(_ node: MathNode?) { self.node = node }
    }

    /// Results by source, so a block is read once rather than on every
    /// update of the reply around it.
    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 400
        return cache
    }()

    static func parse(_ source: String) -> MathNode? {
        let key = source as NSString
        if let hit = cache.object(forKey: key) { return hit.node }
        let node = read(source).flatMap { $0.nests(deeperThan: 2 * maxDepth) ? nil : $0 }
        cache.setObject(Entry(node), forKey: key)
        return node
    }

    private static func read(_ source: String) -> MathNode? {
        guard !source.isEmpty, source.count <= maxLength else { return nil }
        var parser = Parser(characters: Array(source))
        var lines: [[MathNode]] = []
        while true {
            guard let line = try? parser.parseRow() else { return nil }
            lines.append([.row(line.0)])
            if line.1 == .end { break }
            guard line.1 == .newline else { return nil }
        }
        if lines.count > 1, case .row(let last) = lines[lines.count - 1][0], last.isEmpty { lines.removeLast() }
        guard lines.count == 1 else { return .grid(lines, .gather) }
        guard case .row(let nodes) = lines[0][0], !nodes.isEmpty else { return nil }
        return lines[0][0]
    }

    /// Turns a plain `(`…`)` (or `[`…`]`, `\{`…`\}`) around something tall
    /// into delimiters that grow with it.
    private static func pairingDelimiters(_ nodes: [MathNode]) -> [MathNode] {
        let pairs = ["(": ")", "[": "]", "{": "}", "⟨": "⟩", "⌊": "⌋", "⌈": "⌉"]
        var output: [MathNode] = []
        var openers: [Int] = []
        for node in nodes {
            var closer = node
            var scripts: (sub: MathNode?, sup: MathNode?)?
            if case .scripts(let base, let sub, let sup) = node { (closer, scripts) = (base, (sub, sup)) }
            guard case .glyph(let text, _, _) = closer else { output.append(node); continue }
            if pairs[text] != nil, scripts == nil {
                openers.append(output.count)
            } else if let start = openers.last, case .glyph(let open, _, _) = output[start], pairs[open] == text {
                openers.removeLast()
                let inner = Array(output[(start + 1)...])
                if inner.contains(where: \.isTall) {
                    output.removeSubrange(start...)
                    let group = MathNode.delimited(open, .row(inner), text)
                    output.append(scripts.map { .scripts(group, sub: $0.sub, sup: $0.sup) } ?? group)
                    continue
                }
            }
            output.append(node)
        }
        return output
    }

    private struct Unsupported: Error {}

    /// What ended a row: the end of the source, `}`, the `]` of a root's
    /// index, `&`, `\\`, `\right` or `\end`.
    private enum Stop {
        case end, brace, bracket, ampersand, newline, right, endEnvironment
    }

    private enum Letters {
        case upright, bold, italic, doubleStruck, script
    }

    private static let limitFunctions: Set = ["lim", "liminf", "limsup", "max", "min", "sup", "inf", "det", "gcd", "Pr"]
    private static let spaces: [String: Double] = ["\u{2003}": 1, "\u{2003}\u{2003}": 2, "\u{2002}": 0.5, "\u{2009}": 1.0 / 6]
    private static let sizedDelimiters: Set = [
        "big", "Big", "bigg", "Bigg", "bigl", "bigr", "bigm", "Bigl", "Bigr", "Bigm", "biggl", "biggr", "Biggl", "Biggr",
    ]
    private static let accentMarks = [
        "vec": "→", "overrightarrow": "→", "hat": "ˆ", "widehat": "ˆ", "tilde": "˜", "widetilde": "˜",
        "dot": "˙", "ddot": "¨", "check": "ˇ", "breve": "˘", "acute": "´", "grave": "`",
    ]
    private static let environments: [String: (kind: MathGridKind, left: String, right: String)] = [
        "matrix": (.matrix, "", ""), "pmatrix": (.matrix, "(", ")"), "bmatrix": (.matrix, "[", "]"),
        "Bmatrix": (.matrix, "{", "}"), "vmatrix": (.matrix, "|", "|"), "Vmatrix": (.matrix, "‖", "‖"),
        "cases": (.cases, "{", ""), "dcases": (.cases, "{", ""),
        "aligned": (.aligned, "", ""), "align": (.aligned, "", ""), "align*": (.aligned, "", ""), "split": (.aligned, "", ""),
        "gather": (.gather, "", ""), "gather*": (.gather, "", ""), "gathered": (.gather, "", ""),
    ]

    private struct Parser {
        let characters: [Character]
        var index = 0
        var depth = 0
        /// How letters are drawn inside `\mathbb{…}` and the like.
        var letters: Letters?

        private var current: Character? { index < characters.count ? characters[index] : nil }

        /// Reads nodes up to the first stop, which is consumed.
        mutating func parseRow(bracketStops: Bool = false) throws -> ([MathNode], Stop) {
            depth += 1
            defer { depth -= 1 }
            guard depth <= maxDepth else { throw Unsupported() }
            var nodes: [MathNode] = []
            func finish(_ stop: Stop) -> ([MathNode], Stop) { (pairingDelimiters(nodes), stop) }
            while let character = current {
                index += 1
                switch character {
                case "}": return finish(.brace)
                case "]" where bracketStops: return finish(.bracket)
                case "&": return finish(.ampersand)
                case "^", "_":
                    let script = try parseArgument()
                    nodes.append(try attach(script, to: nodes.popLast() ?? .row([]), superscript: character == "^"))
                case "\\":
                    let name = try commandName()
                    switch name {
                    case "\\":
                        skipLineSpacing()
                        return finish(.newline)
                    case "right": return finish(.right)
                    case "end": return finish(.endEnvironment)
                    case "limits", "nolimits":
                        if case .op(let text, let big, _)? = nodes.last {
                            nodes[nodes.count - 1] = .op(text, big: big, limits: name == "limits")
                        }
                    default:
                        if let node = try command(name) { nodes.append(node) }
                    }
                default:
                    if let node = try parseCharacter(character) { nodes.append(node) }
                }
            }
            return finish(.end)
        }

        private func attach(_ script: MathNode, to base: MathNode, superscript: Bool) throws -> MathNode {
            if case .scripts(let inner, let sub, let sup) = base {
                guard (superscript ? sup : sub) == nil else { throw Unsupported() }
                return superscript ? .scripts(inner, sub: sub, sup: script) : .scripts(inner, sub: script, sup: sup)
            }
            return superscript ? .scripts(base, sub: nil, sup: script) : .scripts(base, sub: script, sup: nil)
        }

        /// A braced group, a command or a single character: what `^`, `_`
        /// and command arguments take.
        private mutating func parseArgument() throws -> MathNode {
            depth += 1
            defer { depth -= 1 }
            guard depth <= maxDepth else { throw Unsupported() }
            skipSpaces()
            guard let character = current else { throw Unsupported() }
            index += 1
            let node: MathNode?
            if character == "\\" { node = try command(try commandName()) } else { node = try parseCharacter(character) }
            guard let node else { throw Unsupported() }
            return node
        }

        private mutating func parseCharacter(_ character: Character) throws -> MathNode? {
            if character.isWhitespace { return nil }
            switch character {
            case "{":
                let (nodes, stop) = try parseRow()
                guard stop == .brace else { throw Unsupported() }
                return .row(nodes)
            case "}", "&", "^", "_", "#", "$":
                throw Unsupported()
            case "'":
                var count = 1
                while current == "'" { count += 1; index += 1 }
                return .glyph(String(repeating: "′", count: min(count, 3)), .ordinary, .upright)
            case "~": return .space(0.25)
            case "+": return glyph("+", .binary)
            case "-": return glyph("−", .binary)
            case "*": return glyph("∗", .binary)
            case "=", "<", ">", ":": return glyph(String(character), .relation)
            case "(", "[": return glyph(String(character), .open)
            case ")", "]": return glyph(String(character), .close)
            case ",", ";": return glyph(String(character), .punctuation)
            default:
                if character.isASCII, character.isLetter { return letter(String(character)) }
                if "≤≥≠≈≡∼→←⇒⇔∈∉⊂⊆⊃⊇".contains(character) { return glyph(String(character), .relation) }
                if "×÷±∓·⋅∘∪∩".contains(character) { return glyph(String(character), .binary) }
                return glyph(String(character), .ordinary)
            }
        }

        private mutating func commandName() throws -> String {
            guard let first = current else { throw Unsupported() }
            index += 1
            guard first.isASCII, first.isLetter else { return String(first) }
            var name = String(first)
            while let character = current, character.isASCII, character.isLetter {
                name.append(character)
                index += 1
            }
            if name == "operatorname", current == "*" {
                index += 1
                name += "*"
            }
            return name
        }

        private mutating func command(_ name: String) throws -> MathNode? {
            guard let first = name.first, first.isLetter else { return try symbolCommand(name) }
            if let symbol = TeXConverter.symbols[name] {
                switch symbol.atom {
                case .largeOperator: return .op(symbol.text, big: true, limits: !"∫∬∭∮".contains(symbol.text))
                case .space: return .space(MathLayoutParser.spaces[symbol.text] ?? 1)
                default: return glyph(symbol.text, symbol.atom)
                }
            }
            if TeXConverter.functions.contains(name) {
                return .op(name, big: false, limits: MathLayoutParser.limitFunctions.contains(name))
            }
            if MathLayoutParser.sizedDelimiters.contains(name) {
                let text = try delimiter()
                guard !text.isEmpty else { return nil }
                return glyph(text, "([{⟨⌊⌈".contains(text) ? .open : ")]}⟩⌋⌉".contains(text) ? .close : .ordinary)
            }
            switch name {
            case "frac", "dfrac", "tfrac", "cfrac", "binom", "dbinom", "tbinom":
                let top = try parseArgument()
                let display: Bool? = name.hasPrefix("d") || name == "cfrac" ? true : name.hasPrefix("t") ? false : nil
                guard name.hasSuffix("binom") else { return .fraction(top, try parseArgument(), rule: true, display: display) }
                return .delimited("(", .fraction(top, try parseArgument(), rule: false, display: display), ")")
            case "sqrt":
                skipSpaces()
                var rootIndex: MathNode?
                if current == "[" {
                    index += 1
                    let (nodes, stop) = try parseRow(bracketStops: true)
                    guard stop == .bracket else { throw Unsupported() }
                    rootIndex = .row(nodes)
                }
                return .root(try parseArgument(), index: rootIndex)
            case "text", "textrm", "textnormal", "textup", "textsf", "texttt", "textmd", "mbox", "hbox":
                return .text(try textArgument(), .upright)
            case "textbf":
                return .text(try textArgument(), .bold)
            case "textit", "textsl", "emph":
                return .text(try textArgument(), .italic)
            case "operatorname", "operatorname*":
                let word = try textArgument()
                guard !word.isEmpty, word.allSatisfy({ $0.isLetter || $0 == " " }) else { throw Unsupported() }
                return .op(word, big: false, limits: name.hasSuffix("*"))
            case "mathrm", "mathsf", "mathtt", "mathup": return try styled(.upright)
            case "mathbf", "boldsymbol", "bm", "pmb", "boxed", "fbox": return try styled(.bold)
            case "mathit": return try styled(.italic)
            case "mathbb", "Bbb": return try styled(.doubleStruck)
            case "mathcal", "mathscr": return try styled(.script)
            case "overset", "stackrel":
                let top = try parseArgument()
                return .stack(try parseArgument(), over: top, under: nil)
            case "underset":
                let bottom = try parseArgument()
                return .stack(try parseArgument(), over: nil, under: bottom)
            case "overline", "underline":
                return .bar(try parseArgument(), above: name == "overline")
            case "pmod":
                return .row([.text(" (mod ", .upright), try parseArgument(), glyph(")", .close)])
            case "not":
                guard case .glyph(let text, let atom, let face) = try parseArgument() else { throw Unsupported() }
                return .glyph(TeXConverter.negated[text] ?? text + "\u{0338}", atom, face)
            case "left":
                let left = try delimiter()
                let (nodes, stop) = try parseRow()
                guard stop == .right else { throw Unsupported() }
                let right = try delimiter()
                if nodes.contains(where: \.isTall) { return .delimited(left, .row(nodes), right) }
                let opener = left.isEmpty ? [] : [glyph(left, .open)]
                return .row(opener + nodes + (right.isEmpty ? [] : [glyph(right, .close)]))
            case "begin":
                return try environment()
            case "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle",
                 "nonumber", "notag", "mathstrut", "strut", "allowbreak":
                return nil
            default:
                guard let accent = TeXConverter.accents[name] else { throw Unsupported() }
                var base = try parseArgument()
                if case .row(let nodes) = base, nodes.count == 1 { base = nodes[0] }
                // A combining arrow takes the letter into another font, so
                // `\vec` is always set as a mark over its base.
                if case .glyph(let text, let atom, let face) = base, text.count == 1, name != "vec" {
                    return .glyph(text + accent.mark, atom, face)
                }
                if name == "bar" { return .bar(base, above: true) }
                return .accent(base, MathLayoutParser.accentMarks[name] ?? "ˆ")
            }
        }

        private func symbolCommand(_ name: String) throws -> MathNode? {
            switch name {
            case ",": return .space(3.0 / 18)
            case ":", ">": return .space(4.0 / 18)
            case ";": return .space(5.0 / 18)
            case " ", "\n", "\t": return .space(0.25)
            case "!": return nil
            case "{": return glyph("{", .open)
            case "}": return glyph("}", .close)
            case "|": return glyph("‖", .ordinary)
            case "%", "$", "#", "&", "_": return glyph(name, .ordinary)
            default: throw Unsupported()
            }
        }

        private mutating func environment() throws -> MathNode {
            let name = try environmentName()
            guard let environment = MathLayoutParser.environments[name] else { throw Unsupported() }
            var rows: [[MathNode]] = []
            var cells: [MathNode] = []
            reading: while true {
                let (nodes, stop) = try parseRow()
                cells.append(.row(nodes))
                switch stop {
                case .ampersand:
                    continue
                case .newline:
                    rows.append(cells)
                    cells = []
                case .endEnvironment:
                    guard try environmentName() == name else { throw Unsupported() }
                    // A `\\` before `\end` leaves no row behind it.
                    if cells.count > 1 || !nodes.isEmpty { rows.append(cells) }
                    break reading
                default:
                    throw Unsupported()
                }
            }
            guard !rows.isEmpty, environment.kind != .gather || rows.allSatisfy({ $0.count == 1 }) else { throw Unsupported() }
            let grid = MathNode.grid(rows, environment.kind)
            return environment.left.isEmpty ? grid : .delimited(environment.left, grid, environment.right)
        }

        private mutating func environmentName() throws -> String {
            skipSpaces()
            guard current == "{" else { throw Unsupported() }
            index += 1
            var name = ""
            while let character = current, character != "}" {
                guard character.isLetter || character == "*" else { throw Unsupported() }
                name.append(character)
                index += 1
            }
            guard current == "}" else { throw Unsupported() }
            index += 1
            return name
        }

        /// The delimiter after `\left`, `\right` or `\big`; "" for `.`.
        private mutating func delimiter() throws -> String {
            skipSpaces()
            guard let character = current else { throw Unsupported() }
            index += 1
            if character == "." { return "" }
            if "()[]|".contains(character) { return String(character) }
            guard character == "\\" else { throw Unsupported() }
            let name = try commandName()
            let named = ["{": "{", "}": "}", "|": "‖", "vert": "|", "Vert": "‖"]
            if let text = named[name] { return text }
            guard let symbol = TeXConverter.symbols[name], symbol.atom == .open || symbol.atom == .close else { throw Unsupported() }
            return symbol.text
        }

        /// The braced text of `\text{…}`: braces may nest, and only escaped
        /// characters may follow a backslash.
        private mutating func textArgument() throws -> String {
            skipSpaces()
            guard let first = current else { throw Unsupported() }
            index += 1
            guard first == "{" else { return String(first) }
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

        private mutating func styled(_ style: Letters) throws -> MathNode {
            let saved = letters
            letters = style
            defer { letters = saved }
            return try parseArgument()
        }

        private func glyph(_ text: String, _ atom: TeXConverter.Atom) -> MathNode {
            .glyph(text, atom, letters == .bold ? .bold : .upright)
        }

        /// A letter in the current style; `\mathbb` and `\mathcal` use the
        /// letters Unicode has.
        private func letter(_ text: String) -> MathNode {
            let value = text.unicodeScalars.first?.value ?? 0
            let upper = value < 97
            func scalar(_ code: UInt32) -> String? { UnicodeScalar(code).map { String(Character($0)) } }
            switch letters {
            case nil, .italic: return .glyph(text, .letter, .italic)
            case .bold: return .glyph(text, .letter, .bold)
            case .upright: return .glyph(text, .letter, .upright)
            case .doubleStruck:
                let mapped = TeXConverter.doubleStruck[text] ?? scalar(upper ? 0x1D538 + value - 65 : 0x1D552 + value - 97)
                return .glyph(mapped ?? text, .letter, .upright)
            case .script:
                let mapped = TeXConverter.scriptCapitals[text] ?? (upper ? scalar(0x1D49C + value - 65) : nil)
                return .glyph(mapped ?? text, .letter, .upright)
            }
        }

        private mutating func skipSpaces() {
            while current?.isWhitespace == true { index += 1 }
        }

        /// The optional spacing after `\\`, as in `\\[4pt]`.
        private mutating func skipLineSpacing() {
            guard current == "[", let close = characters[index...].prefix(12).firstIndex(of: "]"),
                  characters[(index + 1)..<close].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" })
            else { return }
            index = close + 1
        }
    }
}
