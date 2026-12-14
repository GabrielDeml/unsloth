// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// Renders assistant Markdown with native layouts for code, tables and lists.
struct MarkdownView: View {
    let text: String
    var isStreaming = false

    @Environment(\.replyImageContext) private var imageContext
    @Environment(\.openURL) private var openURL
    @State private var footnote: Footnote?

    var body: some View {
        let blocks = MarkdownCache.blocks(for: imageContext?.placedTexts[text] ?? text, cache: !isStreaming)
        MarkdownBlocksView(blocks: blocks)
            .environment(\.isStreamingTail, isStreaming)
            .environment(\.isReplyStreaming, isStreaming)
            .sheet(item: $footnote) { FootnoteSheet(footnote: $0) }
            .presentsOverChat(footnote != nil)
            .environment(\.openURL, OpenURLAction { open($0, in: blocks) })
    }

    /// A footnote number shows its note; any other link opens as it would
    /// without this view.
    private func open(_ url: URL, in blocks: [MarkdownBlock]) -> OpenURLAction.Result {
        guard let number = MarkdownParser.footnoteNumber(url) else {
            footnote = nil
            openURL(url)
            return .handled
        }
        // The notes are the reply's last block, numbered in order. The text
        // is kept as tapped: a reply still streaming can renumber its notes.
        if case .list(let notes)? = blocks.last, let note = notes.first(where: { $0.marker == "\(number)." }) {
            footnote = Footnote(number: number, text: note.text)
        }
        return .handled
    }
}

private struct Footnote: Identifiable {
    let number: Int
    let text: String
    var id: Int { number }
}

/// One footnote's text, opened from its number in a reply.
private struct FootnoteSheet: View {
    let footnote: Footnote

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                InlineText(footnote.text)
                    .textDirection(TextDirection.of(footnote.text))
                    .padding(16)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Footnote \(footnote.number)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct StreamingTailKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ReplyStreamingKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    /// True for the last block of a reply that is still streaming, the only
    /// one whose content grows from one snapshot to the next.
    var isStreamingTail: Bool {
        get { self[StreamingTailKey.self] }
        set { self[StreamingTailKey.self] = newValue }
    }

    /// True for every block of a reply that is still streaming.
    var isReplyStreaming: Bool {
        get { self[ReplyStreamingKey.self] }
        set { self[ReplyStreamingKey.self] = newValue }
    }
}

/// Parsed-block cache so scrolling long threads does not re-parse every row.
private enum MarkdownCache {
    private final class Box {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    private static let storage: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 400
        return cache
    }()

    static func blocks(for text: String, cache: Bool) -> [MarkdownBlock] {
        guard cache else { return MarkdownParser.parse(text) }
        let key = text as NSString
        if let hit = storage.object(forKey: key) { return hit.blocks }
        let blocks = MarkdownParser.parse(text)
        storage.setObject(Box(blocks), forKey: key)
        return blocks
    }
}

struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]

    @Environment(\.isStreamingTail) private var isStreamingTail

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { offset, block in
                MarkdownBlockView(block: block)
                    .environment(\.isStreamingTail, isStreamingTail && offset == blocks.count - 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock

    @Environment(\.isStreamingTail) private var isStreamingTail

    var body: some View {
        content.textDirection(direction)
    }

    /// Each block reads the way its own text does, as on the web. Code,
    /// math and a table's columns always run left to right; a table's cells
    /// each follow their own text.
    private var direction: LayoutDirection? {
        switch block {
        case .code, .math, .table: return .leftToRight
        default: return TextDirection.of([block])
        }
    }

    @ViewBuilder private var content: some View {
        switch block {
        case .paragraph(let text):
            InlineText(text)
        case .heading(let level, let text):
            InlineText(text, semibold: true)
                .font(headingFont(level))
                .padding(.top, level <= 2 ? 6 : 2)
        case .code(let language, let text):
            CodeBlockView(language: language, code: text)
        case .math(let text):
            MathBlockView(tex: text, isStreaming: isStreamingTail)
        case .quote(let inner):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.border)
                    .frame(width: 3)
                MarkdownBlocksView(blocks: inner)
                    .foregroundStyle(Theme.mutedForeground)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                    ListItemView(item: item)
                        .environment(\.isStreamingTail, isStreamingTail && offset == items.count - 1)
                }
            }
        case .table(let header, let rows):
            TableBlockView(header: header, rows: rows)
        case .rule:
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.vertical, 4)
        case .image(let image):
            MarkdownImageView(image: image)
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .title2
        case 2: return .title3
        case 3: return .headline
        default: return .subheadline
        }
    }
}

private struct ListItemView: View {
    let item: MarkdownListItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(item.marker)
                .font(item.marker == "•" ? .body.weight(.bold) : .body.monospacedDigit())
                .foregroundStyle(Theme.mutedForeground)
                .frame(minWidth: 18, alignment: .trailing)
            VStack(alignment: .leading, spacing: 8) {
                if !item.text.isEmpty { InlineText(item.text) }
                if !item.children.isEmpty { MarkdownBlocksView(blocks: item.children) }
            }
        }
        .padding(.leading, CGFloat(item.depth) * 18)
    }
}

/// A run of inline Markdown rendered as a single selectable `Text`.
struct InlineText: View {
    private let source: String
    /// Set as headings are; formulas in it are drawn bold.
    private let semibold: Bool

    init(_ source: String, semibold: Bool = false) {
        self.source = source
        self.semibold = semibold
    }

    @Environment(\.isStreamingTail) private var isStreamingTail
    @Environment(\.font) private var font
    @Environment(\.displayScale) private var displayScale
    /// Read so formulas are drawn again when the text size changes.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var width: CGFloat?

    var body: some View {
        // A formula still streaming in stays styled text until the reply
        // moves past it.
        (isStreamingTail ? Text(InlineMarkdown.render(source))
            : InlineFormulaText.text(source, size: InlineFormulaText.pointSize(of: font), bold: semibold,
                                     scale: displayScale, maxWidth: width ?? .infinity))
            .fontWeight(semibold ? .semibold : nil)
            .textSelection(.enabled)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .tint(Theme.link)
    }
}

enum InlineMarkdown {
    /// A formula `keepsMath` answers true for is left as its placeholder.
    static func render(_ source: String, keepsMath: (Int, String) -> Bool = { _, _ in false }) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        // Math is taken out first, so the Markdown parser cannot reach it.
        let prepared = InlineMath.prepare(source)
        let text = InlineHTML.prepare(prepared.text)
        guard var result = try? AttributedString(markdown: text, options: options) else {
            return AttributedString(source)
        }
        if text != prepared.text { InlineHTML.apply(in: &result) }
        for run in result.runs {
            guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
            result[run.range].font = .system(.callout, design: .monospaced)
            result[run.range].backgroundColor = Theme.inlineCodeBackground
        }
        if !prepared.math.isEmpty { MathText.restore(prepared.math, in: &result, keeps: keepsMath) }
        return result
    }
}

// MARK: - Code

struct CodeBlockView: View {
    let language: String
    let code: String
    /// What Share as file names the file; by default `snippet.` and the
    /// language's extension.
    var fileName: String?

    @Environment(\.isStreamingTail) private var isStreamingTail
    @Environment(\.isReplyStreaming) private var isReplyStreaming
    @State private var copied = false
    @State private var previewing = false
    @State private var wraps = false
    @State private var expanded = false
    /// Follows the reader's text size, starting from the web app's code size.
    @ScaledMetric(relativeTo: .footnote) private var codeSize: CGFloat = 13.5

    /// A finished block longer than this shows only its first lines, as the
    /// web app caps a tall block, so one long file does not bury the reply.
    private static let foldThreshold = 30
    private static let foldedLines = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            block
            // Under the block, as in the web app; tapping it opens the Preview.
            if !isReplyStreaming, SVGPicture.canDraw(language: language, code: code) {
                SVGPictureView(source: code) { previewing = true }
                    .id(code)
            }
        }
        .sheet(isPresented: $previewing) {
            if HTMLPreview.isSVG(language: language, code: code) {
                HTMLPreviewSheet(html: HTMLPreview.svgPage(code), title: "SVG preview", exportsHTML: false)
            } else {
                HTMLPreviewSheet(html: code)
            }
        }
        .presentsOverChat(previewing)
    }

    private var block: some View {
        // Counted only once the reply is done: a block never folds while it streams.
        let lineCount = isReplyStreaming ? 0 : code.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        let foldable = lineCount > Self.foldThreshold
        let shown = foldable && !expanded ? Self.firstLines(of: code, Self.foldedLines) : code
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.mutedForeground)
                Spacer()
                if !isReplyStreaming, HTMLPreview.isPreviewable(language: language, code: code) {
                    Button {
                        previewing = true
                    } label: {
                        Label("Preview", systemImage: "play.rectangle")
                            .font(.caption.weight(.medium))
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.mutedForeground)
                    .padding(.trailing, 10)
                }
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    Haptics.tap()
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .labelStyle(.titleAndIcon)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.mutedForeground)
                Menu {
                    Toggle(isOn: $wraps) {
                        Label("Wrap lines", systemImage: "text.justify.left")
                    }
                    Button("Share as file", systemImage: "square.and.arrow.up") {
                        TableShare.present(code, named: fileName ?? Self.fileName(language: language))
                    }
                    // A half-written block is not saved, as on the web.
                    .disabled(isStreamingTail)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.semibold))
                        .frame(minWidth: 32, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(Theme.mutedForeground)
                .padding(.vertical, -6)
                .padding(.trailing, -8)
                .accessibilityLabel("Code options")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Theme.codeHeaderBackground)

            let text = Text(SyntaxHighlighter.highlight(shown, language: language, isStreaming: isStreamingTail))
                .font(.system(size: codeSize, design: .monospaced))
                .lineSpacing(3)
                .textSelection(.enabled)
                .padding(14)
            if wraps {
                text
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) { text }
            }

            if foldable {
                Button {
                    expanded.toggle()
                } label: {
                    Label(expanded ? "Show less" : "Show all \(lineCount) lines",
                          systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.mutedForeground)
                .background(Theme.codeHeaderBackground)
            }
        }
        .background(Theme.codeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.border.opacity(0.6), lineWidth: 0.5)
        )
    }

    private static func firstLines(of code: String, _ count: Int) -> String {
        var seen = 0
        for index in code.utf8.indices where code.utf8[index] == 10 {
            seen += 1
            if seen == count { return String(code[..<index]) }
        }
        return code
    }

    /// The web app's download name: `snippet.` and the language's usual extension.
    static func fileName(language: String) -> String {
        let extensions = [
            "bash": "sh", "c++": "cpp", "c#": "cs", "csharp": "cs", "javascript": "js", "js": "js", "json": "json",
            "jsx": "jsx", "markdown": "md", "md": "md", "python": "py", "py": "py", "ruby": "rb",
            "rust": "rs", "shell": "sh", "sh": "sh", "sql": "sql", "ts": "ts", "tsx": "tsx",
            "typescript": "ts", "svg": "svg", "yaml": "yml", "yml": "yml",
        ]
        let normalized = language.lowercased()
        // Kept short: a file name over the system's limit could not be written.
        let fallback = String(normalized.prefix(32)).replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let ext = extensions[normalized] ?? (fallback.isEmpty ? "txt" : fallback)
        return "snippet.\(ext)"
    }
}

// MARK: - Tables

/// A table in a reply, with copy, share and full screen in a long-press
/// menu on any cell and in the small button under it. A reply that is
/// still streaming offers none of them, as on the web, so a half-written
/// table is never copied.
private struct TableBlockView: View {
    let header: [String]
    let rows: [[String]]

    @Environment(\.isReplyStreaming) private var isReplyStreaming
    @Environment(\.openURL) private var openURL
    @State private var showsFullScreen = false

    private var columnCount: Int {
        max(header.count, rows.map(\.count).max() ?? 0)
    }

    private var actions: TableActions? {
        guard !isReplyStreaming else { return nil }
        return TableActions(header: header, rows: rows) { showsFullScreen = true }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                TableGrid(header: header, rows: rows, actions: actions)
                    // Offer the table the visible width, so it wraps text to fit the
                    // screen, and more than that only when it has too many columns
                    // to stay readable: then it scrolls sideways.
                    .containerRelativeFrame(.horizontal, alignment: .leading) { visible, _ in
                        max(visible, CGFloat(columnCount) * TableLayout.narrowestFlexibleColumn)
                    }
            }
            Menu {
                if let actions { TableActionButtons(actions: actions) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.mutedForeground)
                    .frame(minWidth: 44, minHeight: 28)
                    .contentShape(Rectangle())
                    .opacity(actions == nil ? 0.4 : 1)
            }
            .disabled(actions == nil)
            .accessibilityLabel("Table options")
        }
        // The whole screen, like the app's other viewers: a sheet on iPad
        // would be narrower than the table in the reply.
        .fullScreenCover(isPresented: $showsFullScreen) {
            TableFullScreenSheet(header: header, rows: rows)
                // A footnote's note opens from the reply, which cannot
                // present it over this cover.
                .environment(\.openURL, OpenURLAction { url in
                    guard MarkdownParser.footnoteNumber(url) == nil else { return .discarded }
                    openURL(url)
                    return .handled
                })
        }
        .presentsOverChat(showsFullScreen)
    }
}

/// The cells of a table, bordered. With `actions`, a long press on a cell
/// offers copying that cell and the table actions.
struct TableGrid: View {
    let header: [String]
    let rows: [[String]]
    var actions: TableActions?

    private var columnCount: Int {
        max(header.count, rows.map(\.count).max() ?? 0)
    }

    var body: some View {
        TableLayout(columns: columnCount) {
            ForEach(0..<columnCount, id: \.self) { column in
                cellView(column < header.count ? header[column] : "", isHeader: true, isLastRow: rows.isEmpty)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                ForEach(0..<columnCount, id: \.self) { column in
                    cellView(
                        column < row.count ? row[column] : "",
                        isHeader: false,
                        isLastRow: index == rows.count - 1
                    )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 0.5)
        )
    }

    /// A cell fills the slot the layout gives it, so the header tint and the
    /// row rules span the full column width and row height.
    private func cellView(_ text: String, isHeader: Bool, isLastRow: Bool) -> some View {
        Text(InlineMarkdown.render(text))
            .font(isHeader ? .subheadline.weight(.semibold) : .subheadline)
            .textSelection(.enabled)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .textDirection(TextDirection.of(text))
            .background(isHeader ? Theme.codeHeaderBackground : Color.clear)
            .overlay(alignment: .bottom) {
                if !isLastRow {
                    Rectangle().fill(Theme.border.opacity(0.7)).frame(height: 0.5)
                }
            }
            .modifier(CellMenu(text: text, actions: actions))
    }
}

/// The long-press menu of a cell: copy the cell, then the table actions.
/// Without actions the cell is left alone, so its text stays selectable
/// the usual way.
private struct CellMenu: ViewModifier {
    let text: String
    let actions: TableActions?

    func body(content: Content) -> some View {
        if let actions {
            content
                // The whole cell answers a long press, not only its text.
                .contentShape(Rectangle())
                .contextMenu {
                    Button("Copy cell", systemImage: "doc.on.doc") {
                        TableActions.copy(TableExport.plainText(text))
                    }
                    Divider()
                    TableActionButtons(actions: actions)
                }
        } else {
            content
        }
    }
}

/// Lays cells out row by row in `columns` columns. A column is as wide as its
/// widest cell; when the table is offered less width than that, the widest
/// columns are narrowed to share what is left and their text wraps. A row is
/// as tall as its tallest cell once the text has wrapped. `Grid` sizes rows
/// before it knows the wrapped height, which squeezes multi-line cells.
private struct TableLayout: Layout {
    let columns: Int

    /// Columns are never narrowed below this to make a table fit.
    static let narrowestFlexibleColumn: CGFloat = 96
    private static let minColumnWidth: CGFloat = 64
    private static let maxColumnWidth: CGFloat = 284

    struct Metrics {
        /// The width each column would like.
        var natural: [CGFloat] = []
        /// The widths and row heights last worked out, and the width they fit.
        var fittedWidth: CGFloat?
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Metrics {
        Metrics(natural: naturalWidths(subviews))
    }

    func updateCache(_ cache: inout Metrics, subviews: Subviews) {
        cache = Metrics(natural: naturalWidths(subviews))
    }

    private func naturalWidths(_ subviews: Subviews) -> [CGFloat] {
        guard columns > 0 else { return [] }
        var widths = [CGFloat](repeating: Self.minColumnWidth, count: columns)
        for (index, subview) in subviews.enumerated() {
            let ideal = subview.sizeThatFits(.unspecified).width
            let column = index % columns
            widths[column] = max(widths[column], min(ideal.rounded(.up), Self.maxColumnWidth))
        }
        return widths
    }

    /// Narrows the widest columns until the table is `available` wide:
    /// columns that need less than an equal share keep their width and the
    /// others split the rest.
    private func fit(_ natural: [CGFloat], into available: CGFloat) -> [CGFloat] {
        guard natural.reduce(0, +) > available else { return natural }
        var widths = natural
        var remaining = available
        let order = natural.indices.sorted { natural[$0] < natural[$1] }
        for (position, column) in order.enumerated() {
            let share = remaining / CGFloat(order.count - position)
            if natural[column] <= share {
                remaining -= natural[column]
            } else {
                for rest in order[position...] { widths[rest] = share.rounded(.down) }
                break
            }
        }
        return widths
    }

    private func resolve(_ proposal: ProposedViewSize, subviews: Subviews, cache: inout Metrics) {
        let available = proposal.width ?? .infinity
        if cache.fittedWidth == available { return }
        let widths = fit(cache.natural, into: available)
        var heights = [CGFloat](repeating: 0, count: columns > 0 ? (subviews.count + columns - 1) / columns : 0)
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: widths[index % columns], height: nil))
            heights[index / columns] = max(heights[index / columns], size.height.rounded(.up))
        }
        cache.fittedWidth = available
        cache.widths = widths
        cache.heights = heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Metrics) -> CGSize {
        resolve(proposal, subviews: subviews, cache: &cache)
        return CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Metrics) {
        guard columns > 0 else { return }
        if cache.fittedWidth == nil {
            resolve(ProposedViewSize(width: bounds.width, height: nil), subviews: subviews, cache: &cache)
        }
        var y = bounds.minY
        for row in cache.heights.indices {
            var x = bounds.minX
            for column in 0..<columns {
                let index = row * columns + column
                guard index < subviews.count else { break }
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    proposal: ProposedViewSize(width: cache.widths[column], height: cache.heights[row])
                )
                x += cache.widths[column]
            }
            y += cache.heights[row]
        }
    }
}
