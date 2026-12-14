// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

extension VerticalAlignment {
    private enum MathBaseline: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.firstTextBaseline] }
    }

    /// The baseline the pieces of a formula sit on.
    static let mathBaseline = VerticalAlignment(MathBaseline.self)
}

/// A display formula laid out in two dimensions, in the surrounding text
/// colour: stacked fractions, roots, limits, growing delimiters, matrices
/// and aligned rows. VoiceOver reads its TeX.
struct MathFormulaView: View, Equatable {
    let node: MathNode
    let tex: String
    /// The body text size the formula is set at.
    let size: CGFloat
    /// Set in a line of text, in TeX's text style: smaller fractions, and
    /// limits beside big operators.
    var inline = false

    /// The node is read from the TeX, so a reply still streaming below the
    /// formula does not rebuild it.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.tex == rhs.tex && lhs.size == rhs.size && lhs.inline == rhs.inline }

    var body: some View {
        MathNodeView(node: node, style: inline ? 1 : 0, base: size)
            .fixedSize()
            .padding(.vertical, inline ? 0 : 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tex)
    }
}

private struct MathNodeView: View {
    let node: MathNode
    /// As in TeX: 0 display, 1 text, 2 script, 3 script of a script.
    let style: Int
    let base: CGFloat
    /// An aligned row's right-hand cell, which spaces a leading `=` as if
    /// the left-hand side stood before it.
    var continuesRow = false

    private var size: CGFloat { base * [1, 1, 0.7, 0.55][style] }
    private var scriptStyle: Int { min(max(style, 1) + 1, 3) }
    private var stroke: StrokeStyle { StrokeStyle(lineWidth: max(1, 0.06 * size), lineCap: .round, lineJoin: .round) }

    var body: some View {
        switch node {
        case .glyph(let text, _, let face), .text(let text, let face):
            Text(text).font(font(face)).fixedSize()
        case .space(let width):
            Color.clear.frame(width: max(0, width * size), height: 0)
        case .op(let text, let big, _):
            if big {
                let opSize = size * (style == 0 ? ("∫∬∭∮".contains(text) ? 2 : 1.6) : 1.2)
                // Trimmed to the symbol's own height and centred on the
                // fraction bar's line, as TeX sets large operators.
                Text(text).font(.system(size: opSize)).fixedSize()
                    .padding(.vertical, -0.2 * opSize)
                    .alignmentGuide(.mathBaseline) { $0.height / 2 + 0.25 * size }
            } else {
                Text(text).font(font(.upright)).fixedSize()
            }
        case .row(let nodes):
            MathLayout(kind: .row(gaps(nodes)), size: size) {
                ForEach(nodes.indices, id: \.self) { MathNodeView(node: nodes[$0], style: style, base: base) }
            }
        case .fraction(let numerator, let denominator, let rule, let display):
            let parts = display.map { $0 ? 1 : 2 } ?? min(style + 1, 3)
            MathLayout(kind: .fraction, size: size) {
                MathNodeView(node: numerator, style: parts, base: base)
                Rectangle().opacity(rule ? 1 : 0)
                MathNodeView(node: denominator, style: parts, base: base)
            }
        case .root(let radicand, let index):
            MathLayout(kind: .root, size: size) {
                RadicalShape(sign: 0.6 * size).stroke(style: stroke)
                MathNodeView(node: radicand, style: style, base: base)
                if let index { MathNodeView(node: index, style: 3, base: base) }
            }
        case .scripts(let nucleus, let sub, let sup):
            let kind: MathLayout.Kind = hasLimits(nucleus) ? .limits(hasOver: sup != nil)
                : .scripts(hasSup: sup != nil, largeOperator: nucleus.atom == .largeOperator)
            MathLayout(kind: kind, size: size) {
                MathNodeView(node: nucleus, style: style, base: base)
                if let sup { MathNodeView(node: sup, style: scriptStyle, base: base) }
                if let sub { MathNodeView(node: sub, style: scriptStyle, base: base) }
            }
        case .stack(let nucleus, let over, let under):
            MathLayout(kind: .limits(hasOver: over != nil), size: size) {
                MathNodeView(node: nucleus, style: style, base: base)
                if let over { MathNodeView(node: over, style: scriptStyle, base: base) }
                if let under { MathNodeView(node: under, style: scriptStyle, base: base) }
            }
        case .accent(let nucleus, let mark):
            MathLayout(kind: .accent(arrow: mark == "→"), size: size) {
                MathNodeView(node: nucleus, style: style, base: base)
                Text(mark).font(.system(size: 0.8 * size)).fixedSize()
            }
        case .bar(let content, let above):
            MathLayout(kind: .bar(above: above), size: size) {
                MathNodeView(node: content, style: style, base: base)
                Rectangle()
            }
        case .delimited(let left, let content, let right):
            MathLayout(kind: .delimited(left, right), size: size) {
                DelimiterShape(delimiter: left).stroke(style: stroke)
                MathNodeView(node: content, style: style, base: base)
                DelimiterShape(delimiter: right).stroke(style: stroke)
            }
        case .grid(let rows, let kind):
            let columns = rows.map(\.count).max() ?? 1
            let cells = rows.flatMap { $0 + Array(repeating: MathNode.row([]), count: columns - $0.count) }
            MathLayout(kind: .grid(columns: columns, kind), size: size) {
                ForEach(cells.indices, id: \.self) { position in
                    MathNodeView(node: cells[position], style: kind == .matrix || kind == .cases ? max(style, 1) : style,
                                 base: base, continuesRow: kind == .aligned && position % columns % 2 == 1)
                }
            }
        }
    }

    private func font(_ face: MathFace) -> Font {
        switch face {
        case .italic: return .system(size: size).italic()
        case .upright: return .system(size: size)
        case .bold: return .system(size: size).bold()
        }
    }

    /// `\sum`, `\lim` and the like carry their limits above and below only
    /// in display style.
    private func hasLimits(_ nucleus: MathNode) -> Bool {
        if case .op(_, _, limits: true) = nucleus { return style == 0 }
        return false
    }

    /// The space before each piece of a row, from TeX's spacing between
    /// operators, relations and punctuation.
    private func gaps(_ nodes: [MathNode]) -> [CGFloat] {
        let atoms = nodes.map(\.atom)
        var previous: TeXConverter.Atom? = continuesRow ? .ordinary : nil
        return atoms.indices.map { position in
            var atom = atoms[position]
            guard atom != .space else { return 0 }
            if atom == .binary {
                let next = atoms[(position + 1)...].first { $0 != .space }
                let unaryBefore: [TeXConverter.Atom] = [.binary, .relation, .open, .punctuation, .largeOperator, .function]
                if previous.map(unaryBefore.contains) ?? true || next.map([.relation, .close, .punctuation].contains) ?? true {
                    atom = .ordinary
                }
            }
            let gap = previous.map { Self.spacing($0, atom, script: style >= 2) } ?? 0
            previous = atom
            return gap * size / 18
        }
    }

    private static func spacing(_ left: TeXConverter.Atom, _ right: TeXConverter.Atom, script: Bool) -> CGFloat {
        if left == .binary || right == .binary { return script ? 0 : 4 }
        if left == .relation || right == .relation { return script || left == right || left == .open ? 0 : 5 }
        if left == .punctuation { return script ? 0 : 3 }
        let operators: [TeXConverter.Atom] = [.largeOperator, .function]
        if operators.contains(left), [.letter, .ordinary, .largeOperator, .function].contains(right) { return 3 }
        if [.letter, .ordinary, .close].contains(left), operators.contains(right) { return 3 }
        return 0
    }
}

/// Places a formula's pieces around a shared baseline.
private struct MathLayout: Layout {
    enum Kind {
        /// Pieces side by side, with the space before each.
        case row([CGFloat])
        /// Numerator, rule, denominator.
        case fraction
        /// Radical sign, radicand, then the index if any.
        case root
        /// Nucleus, then the superscript if `hasSup`, then the subscript.
        case scripts(hasSup: Bool, largeOperator: Bool)
        /// Nucleus, then what goes over it if `hasOver`, then what goes under.
        case limits(hasOver: Bool)
        /// Nucleus, then the mark over it.
        case accent(arrow: Bool)
        /// Content, then its rule.
        case bar(above: Bool)
        /// Left delimiter, content, right delimiter.
        case delimited(String, String)
        /// Cells row by row.
        case grid(columns: Int, MathGridKind)
    }

    let kind: Kind
    let size: CGFloat

    private struct Box {
        var width: CGFloat
        var ascent: CGFloat
        var descent: CGFloat
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = arrange(subviews).frames
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guide == .mathBaseline ? bounds.minY + arrange(subviews).baseline : nil
    }

    /// Each piece's frame, from the top left of the whole, and the baseline.
    private func arrange(_ subviews: Subviews) -> (frames: [CGRect], baseline: CGFloat) {
        let boxes = subviews.map { subview in
            let dimensions = subview.dimensions(in: .unspecified)
            let baseline = dimensions[.mathBaseline]
            return Box(width: dimensions.width, ascent: baseline, descent: dimensions.height - baseline)
        }
        let frames = layout(boxes)
        let top = frames.map(\.minY).min() ?? 0
        return (frames.map { $0.offsetBy(dx: 0, dy: -top) }, -top)
    }

    /// Frames around a baseline at y = 0.
    private func layout(_ boxes: [Box]) -> [CGRect] {
        func place(_ box: Box, x: CGFloat, baseline: CGFloat) -> CGRect {
            CGRect(x: x, y: baseline - box.ascent, width: box.width, height: box.ascent + box.descent)
        }
        // The fraction bar's height above the baseline, and its thickness.
        let axis = 0.25 * size
        let rule = max(1, 0.05 * size)
        switch kind {
        case .row(let gaps):
            var x: CGFloat = 0
            return zip(boxes, gaps).map { box, gap in
                x += gap
                defer { x += box.width }
                return place(box, x: x, baseline: 0)
            }
        case .fraction:
            let (top, bottom) = (boxes[0], boxes[2])
            let width = max(top.width, bottom.width) + 0.2 * size
            let ruleY = -axis - rule / 2
            return [place(top, x: (width - top.width) / 2, baseline: ruleY - 0.1 * size - top.descent),
                    CGRect(x: 0, y: ruleY, width: width, height: rule),
                    place(bottom, x: (width - bottom.width) / 2, baseline: ruleY + rule + 0.05 * size + bottom.ascent)]
        case .root:
            let radicand = boxes[1]
            let sign = 0.6 * size
            let top = -radicand.ascent - 0.1 * size - rule
            let height = radicand.descent - top
            var x: CGFloat = 0
            var index: CGRect?
            if boxes.count > 2 {
                x = max(0, boxes[2].width - 0.5 * sign)
                index = place(boxes[2], x: x + 0.5 * sign - boxes[2].width, baseline: top + 0.45 * height)
            }
            return [CGRect(x: x, y: top, width: sign + radicand.width + 0.1 * size, height: height),
                    place(radicand, x: x + sign, baseline: 0)] + (index.map { [$0] } ?? [])
        case .scripts(let hasSup, let largeOperator):
            let nucleus = boxes[0]
            let x = nucleus.width + 0.05 * size
            var frames = [place(nucleus, x: 0, baseline: 0)]
            var supShift: CGFloat = 0
            // An integral's limits sit by its top and bottom ends.
            let drop = largeOperator ? (up: 0.45 * size, down: 0.05 * size) : (up: 0.6 * size, down: 0.3 * size)
            if hasSup {
                supShift = max(0.38 * size, nucleus.ascent - drop.up)
                frames.append(place(boxes[1], x: x, baseline: -supShift))
            }
            if boxes.count > (hasSup ? 2 : 1), let sub = boxes.last {
                let shift = max(0.2 * size, nucleus.descent - drop.down, hasSup ? 0.62 * size - supShift : 0)
                frames.append(place(sub, x: x, baseline: shift))
            }
            return frames
        case .limits(let hasOver):
            let nucleus = boxes[0]
            let width = boxes.map(\.width).max() ?? 0
            var frames = [place(nucleus, x: (width - nucleus.width) / 2, baseline: 0)]
            if hasOver {
                frames.append(place(boxes[1], x: (width - boxes[1].width) / 2, baseline: -nucleus.ascent - boxes[1].descent))
            }
            if boxes.count > (hasOver ? 2 : 1), let under = boxes.last {
                frames.append(place(under, x: (width - under.width) / 2, baseline: nucleus.descent + under.ascent))
            }
            return frames
        case .accent(let arrow):
            let (nucleus, mark) = (boxes[0], boxes[1])
            return [place(nucleus, x: 0, baseline: 0),
                    place(mark, x: (nucleus.width - mark.width) / 2, baseline: -nucleus.ascent + (arrow ? 0.35 : 0.68) * size)]
        case .bar(let above):
            let content = boxes[0]
            let y = above ? -content.ascent + 0.1 * size - rule : content.descent - 0.1 * size
            return [place(content, x: 0, baseline: 0), CGRect(x: 0, y: y, width: content.width, height: rule)]
        case .delimited(let left, let right):
            let content = boxes[1]
            let half = max(content.ascent - axis, content.descent + axis, 0.6 * size)
            let (leftWidth, rightWidth) = (delimiterWidth(left, height: 2 * half), delimiterWidth(right, height: 2 * half))
            let x = leftWidth + (left.isEmpty ? 0 : 0.1 * size)
            let end = x + content.width + (right.isEmpty ? 0 : 0.1 * size)
            return [CGRect(x: 0, y: -axis - half, width: leftWidth, height: 2 * half),
                    place(content, x: x, baseline: 0),
                    CGRect(x: end, y: -axis - half, width: rightWidth, height: 2 * half)]
        case .grid(let columns, let gridKind):
            var widths = [CGFloat](repeating: 0, count: columns)
            for (position, box) in boxes.enumerated() { widths[position % columns] = max(widths[position % columns], box.width) }
            var frames: [CGRect] = []
            var y: CGFloat = 0
            for start in stride(from: 0, to: boxes.count, by: columns) {
                let cells = boxes[start..<(start + columns)]
                let ascent = cells.map(\.ascent).max() ?? 0
                var x: CGFloat = 0
                for (column, box) in cells.enumerated() {
                    if column > 0 {
                        switch gridKind {
                        case .matrix: x += 0.8 * size
                        case .cases: x += 1.2 * size
                        case .aligned: x += column % 2 == 1 ? 0 : 1.5 * size
                        case .gather: break
                        }
                    }
                    let slack = widths[column] - box.width
                    let leading = gridKind == .cases || (gridKind == .aligned && column % 2 == 1)
                    let offset = leading ? 0 : gridKind == .aligned ? slack : slack / 2
                    frames.append(place(box, x: x + offset, baseline: y + ascent))
                    x += widths[column]
                }
                y += ascent + (cells.map(\.descent).max() ?? 0) + (gridKind == .matrix ? 0.15 : 0.3) * size
            }
            // Centred on the fraction bar's line, as TeX sets matrices.
            let height = y - (gridKind == .matrix ? 0.15 : 0.3) * size
            return frames.map { $0.offsetBy(dx: 0, dy: -height / 2 - axis) }
        }
    }

    private func delimiterWidth(_ delimiter: String, height: CGFloat) -> CGFloat {
        switch delimiter {
        case "": return 0
        case "|": return 0.2 * size
        case "(", ")", "{", "}": return 0.4 * size + 0.03 * height
        default: return 0.35 * size
        }
    }
}

/// A radical sign whose bar runs over the whole width.
private struct RadicalShape: Shape {
    let sign: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.6))
        path.addLine(to: CGPoint(x: rect.minX + sign * 0.2, y: rect.minY + rect.height * 0.5))
        path.addLine(to: CGPoint(x: rect.minX + sign * 0.5, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + sign * 0.9, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

/// A delimiter drawn to any height.
private struct DelimiterShape: Shape {
    let delimiter: String

    func path(in rect: CGRect) -> Path {
        // Drawn as the opening form, mirrored for a closing one.
        let closing = [")", "]", "}", "⟩", "⌋", "⌉"].contains(delimiter)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: closing ? rect.maxX - x * rect.width : rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        var path = Path()
        switch delimiter {
        case "(", ")":
            path.move(to: point(0.9, 0))
            path.addQuadCurve(to: point(0.9, 1), control: point(-0.5, 0.5))
        case "[", "]", "⌊", "⌋", "⌈", "⌉":
            path.move(to: point(["⌊", "⌋"].contains(delimiter) ? 0.25 : 0.85, 0))
            path.addLine(to: point(0.25, 0))
            path.addLine(to: point(0.25, 1))
            if !["⌈", "⌉"].contains(delimiter) { path.addLine(to: point(0.85, 1)) }
        case "{", "}":
            let curl = min(0.15, rect.width / max(rect.height, 1))
            path.move(to: point(0.9, 0))
            path.addQuadCurve(to: point(0.5, curl), control: point(0.5, 0))
            path.addLine(to: point(0.5, 0.5 - curl))
            path.addQuadCurve(to: point(0.1, 0.5), control: point(0.5, 0.5))
            path.addQuadCurve(to: point(0.5, 0.5 + curl), control: point(0.5, 0.5))
            path.addLine(to: point(0.5, 1 - curl))
            path.addQuadCurve(to: point(0.9, 1), control: point(0.5, 1))
        case "⟨", "⟩":
            path.move(to: point(0.85, 0))
            path.addLine(to: point(0.15, 0.5))
            path.addLine(to: point(0.85, 1))
        case "|":
            path.move(to: point(0.5, 0))
            path.addLine(to: point(0.5, 1))
        case "‖":
            path.move(to: point(0.3, 0))
            path.addLine(to: point(0.3, 1))
            path.move(to: point(0.7, 0))
            path.addLine(to: point(0.7, 1))
        default:
            break
        }
        return path
    }
}
