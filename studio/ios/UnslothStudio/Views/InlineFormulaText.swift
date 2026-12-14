// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// A run of inline Markdown as one `Text`, with each formula that needs two
/// dimensions (a fraction, root, big operator with limits, matrix or grown
/// bracket) drawn by `MathFormulaView` into an image that sits on the line
/// like a word. Other formulas stay styled text.
@MainActor
enum InlineFormulaText {
    /// A drawn formula, cut to its ink: a mask that takes the text colour,
    /// and how far it reaches below the baseline.
    private final class Drawing {
        let image: Image
        let width: CGFloat
        let descent: CGFloat

        init(image: Image, width: CGFloat, descent: CGFloat) {
            self.image = image
            self.width = width
            self.descent = descent
        }
    }

    private static let drawings: NSCache<NSString, Drawing> = {
        let cache = NSCache<NSString, Drawing>()
        cache.countLimit = 400
        cache.totalCostLimit = 32 << 20
        return cache
    }()

    /// `source` at `size` points; formulas wider than `maxWidth` stay text.
    static func text(_ source: String, size: CGFloat, bold: Bool, scale: CGFloat, maxWidth: CGFloat) -> Text {
        var kept: [Character: String] = [:]
        let attributed = InlineMarkdown.render(source) { index, tex in
            guard let node = MathLayoutParser.parse(tex), needsLayout(node) else { return false }
            kept[InlineMath.placeholder(index)] = tex
            return true
        }
        guard !kept.isEmpty else { return Text(attributed) }

        var pieces: [Text] = []
        var start = attributed.startIndex
        var index = start
        while index < attributed.endIndex {
            let next = attributed.characters.index(after: index)
            if let tex = kept[attributed.characters[index]] {
                pieces.append(Text(AttributedString(attributed[start..<index])))
                let around = attributed[index..<next].runs.first?.attributes
                let strong = around?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
                if let drawing = draw(tex, size: size, bold: bold || strong, scale: scale), drawing.width <= maxWidth {
                    // An image adds its full height above the baseline to the line, and a lowered
                    // one its font's descent too: a tiny font keeps that to the formula's depth.
                    let piece = Text(drawing.image).baselineOffset(-drawing.descent).font(.system(size: 1))
                    pieces.append(around?.link == nil ? piece : piece.foregroundStyle(Theme.link))
                } else {
                    pieces.append(Text(MathText.inline(tex, around: around)))
                }
                start = next
            }
            index = next
        }
        pieces.append(Text(AttributedString(attributed[start...])))
        return pieces.dropFirst().reduce(pieces[0]) { Text("\($0)\($1)") }
    }

    /// The text size of the font a view is set in, following Dynamic Type.
    static func pointSize(of font: Font?) -> CGFloat {
        let styles: [(Font, UIFont.TextStyle)] = [
            (.largeTitle, .largeTitle), (.title, .title1), (.title2, .title2), (.title3, .title3),
            (.headline, .headline), (.subheadline, .subheadline), (.callout, .callout),
            (.footnote, .footnote), (.caption, .caption1), (.caption2, .caption2),
        ]
        let style = styles.first { $0.0 == font }?.1 ?? .body
        return UIFont.preferredFont(forTextStyle: style).pointSize
    }

    private static func needsLayout(_ node: MathNode) -> Bool {
        switch node {
        case .fraction, .root, .delimited, .grid: return true
        case .scripts(.op(_, big: true, _), _, _): return true
        case .glyph, .text, .space, .op: return false
        case .row(let nodes): return nodes.contains(where: needsLayout)
        case .scripts(let base, let sub, let sup), .stack(let base, let sub, let sup):
            return [base, sub, sup].contains { $0.map(needsLayout) == true }
        case .accent(let node, _), .bar(let node, _): return needsLayout(node)
        }
    }

    private static func draw(_ tex: String, size: CGFloat, bold: Bool, scale: CGFloat) -> Drawing? {
        let key = "\(size)|\(bold)|\(scale)|\(tex)" as NSString
        if let hit = drawings.object(forKey: key) { return hit }
        guard let node = MathLayoutParser.parse(tex) else { return nil }
        let baseline = BaselineProbe.Result()
        let margin = (size / 2).rounded()
        // The margin keeps ink that reaches past the layout, as a big
        // operator's or a slanted letter's does; what holds no ink is cut off below.
        let renderer = ImageRenderer(content: BaselineProbe(result: baseline) {
            MathFormulaView(node: node, tex: tex, size: size, inline: true)
                .bold(bold)
                .padding(margin)
        })
        renderer.scale = scale
        guard let image = renderer.cgImage, let ink = ink(of: image) else { return nil }
        // Sideways it keeps the layout's width, so it is spaced as laid out,
        // widened only where ink reaches past it.
        let inset = Int(margin * scale)
        let left = min(ink.columns.lowerBound, inset)
        let right = max(ink.columns.upperBound, image.width - inset)
        guard let cropped = image.cropping(to: CGRect(x: left, y: ink.rows.lowerBound, width: right - left, height: ink.rows.count)),
              let mask = mask(of: cropped)
        else { return nil }
        let drawing = Drawing(
            image: Image(mask, scale: scale, label: Text(tex)).renderingMode(.template),
            width: CGFloat(right - left) / scale,
            descent: CGFloat(ink.rows.upperBound) / scale - baseline.value
        )
        drawings.setObject(drawing, forKey: key, cost: mask.bytesPerRow * mask.height)
        return drawing
    }

    /// The image's alpha alone, in its own pixels: the template needs no
    /// more, and a crop would keep the whole drawing alive.
    private static func mask(of image: CGImage) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// The rows and columns of the image that hold any ink.
    private static func ink(of image: CGImage) -> (rows: Range<Int>, columns: Range<Int>)? {
        let (width, height) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: 4 * width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var (top, bottom, left, right) = (height, 0, width, 0)
        for row in 0..<height {
            for column in 0..<width where pixels[4 * (width * row + column) + 3] != 0 {
                (top, bottom) = (min(top, row), max(bottom, row + 1))
                (left, right) = (min(left, column), max(right, column + 1))
            }
        }
        return top < bottom ? (top..<bottom, left..<right) : nil
    }
}

/// Lays out its one view as it is, noting where the formula's baseline
/// falls so the image can be lowered onto the line's.
private struct BaselineProbe: Layout {
    final class Result {
        var value: CGFloat = 0
    }

    let result: Result

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let dimensions = subview.dimensions(in: .unspecified)
        result.value = dimensions[.mathBaseline]
        return CGSize(width: dimensions.width, height: dimensions.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .unspecified)
    }
}
