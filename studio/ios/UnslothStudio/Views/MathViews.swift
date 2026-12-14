// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// Draws converted math as styled text: scripts in a smaller size, moved
/// off the baseline.
enum MathText {
    static func attributed(_ runs: [MathRun]) -> AttributedString {
        // Offsets follow the reader's text size.
        let size = UIFont.preferredFont(forTextStyle: .body).pointSize
        var result = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            if run.level > 0 {
                var font: Font = run.level == 1 ? .caption : .caption2
                if run.italic { font = font.italic() }
                if run.bold { font = font.bold() }
                piece.font = font
            } else {
                var intent: InlinePresentationIntent = []
                if run.italic { intent.insert(.emphasized) }
                if run.bold { intent.insert(.stronglyEmphasized) }
                if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            }
            if run.raise != 0 { piece.swiftUI.baselineOffset = (run.raise * size).rounded() }
            result += piece
        }
        return result
    }

    /// Puts the formulas `InlineMath.prepare` took out back in place of
    /// their placeholders, keeping the emphasis or link around them. A
    /// formula `keeps` answers true for keeps its placeholder.
    static func restore(_ math: [String], in text: inout AttributedString,
                        keeps: (Int, String) -> Bool = { _, _ in false }) {
        for (index, tex) in math.enumerated() {
            guard !keeps(index, tex), let range = text.range(of: String(InlineMath.placeholder(index))) else { continue }
            text.replaceSubrange(range, with: inline(tex, around: text[range].runs.first?.attributes))
        }
    }

    /// An inline formula, or its TeX styled as code when it uses something
    /// the conversion does not handle.
    static func inline(_ tex: String, around: AttributeContainer?) -> AttributedString {
        var formula: AttributedString
        if let runs = TeXConverter.convert(tex, display: false) {
            formula = attributed(runs)
        } else {
            formula = AttributedString(tex)
            formula.font = .system(.callout, design: .monospaced)
            formula.backgroundColor = Theme.inlineCodeBackground
        }
        if let around { formula.mergeAttributes(around, mergePolicy: .keepCurrent) }
        return formula
    }
}

/// A display formula, centred, scrolling sideways when it is wider than
/// the reply. TeX the layout does not read is drawn as styled text, and
/// TeX that does not convert shows as source in a code box.
struct MathBlockView: View {
    let tex: String
    /// The block may still be cut short, so it is drawn as styled text
    /// until the reply moves past it.
    var isStreaming = false

    /// Read so the formula is rebuilt, and its script offsets follow, when
    /// the text size changes.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if !isStreaming, let node = MathLayoutParser.parse(tex) {
            let formula = MathFormulaView(node: node, tex: tex, size: UIFont.preferredFont(forTextStyle: .body).pointSize)
                .equatable()
            ViewThatFits(in: .horizontal) {
                formula
                ScrollView(.horizontal, showsIndicators: false) { formula }
            }
            .frame(maxWidth: .infinity)
        } else if let runs = TeXConverter.convert(tex, display: true) {
            let formula = Text(MathText.attributed(runs))
                .multilineTextAlignment(.center)
                .lineSpacing(6)
                .textSelection(.enabled)
                .fixedSize()
                .padding(.vertical, 4)
            ViewThatFits(in: .horizontal) {
                formula
                ScrollView(.horizontal, showsIndicators: false) { formula }
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(tex)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
            }
            .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
