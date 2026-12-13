// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// What a document search found, as the web card shows it: how many
/// passages from how many documents, each document with the pages it was
/// cited at, and the passages themselves behind a disclosure.
struct KnowledgeSourcesView: View {
    let results: KnowledgeResults

    @State private var showAllDocuments = false
    @State private var showPassages = false
    @State private var showAllPassages = false

    /// The model picks how many results to fetch, so a big search could
    /// list very many; the rest wait behind "Show more".
    private static let shownLimit = 20

    var body: some View {
        let documents = results.documents
        let shownDocuments = showAllDocuments ? documents : Array(documents.prefix(Self.shownLimit))
        let passageCount = results.passageCount
        VStack(alignment: .leading, spacing: 10) {
            Text(summary(passages: results.sources.count, documents: documents.count))
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(shownDocuments.enumerated()), id: \.offset) { index, document in
                    documentRow(document, number: index + 1)
                }
            }
            if shownDocuments.count < documents.count {
                textButton("Show \(documents.count - shownDocuments.count) more") { showAllDocuments = true }
            }
            if passageCount > 0 {
                textButton(showPassages ? "Hide passages" : "Show passages (\(passageCount))") {
                    withAnimation(.snappy(duration: 0.2)) { showPassages.toggle() }
                }
                .accessibilityValue(showPassages ? "Shown" : "Hidden")
            }
            if showPassages {
                passages
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func summary(passages: Int, documents: Int) -> String {
        "\(passages) passage\(passages == 1 ? "" : "s") from \(documents) document\(documents == 1 ? "" : "s")"
    }

    private func documentRow(_ document: KnowledgeSource, number: Int) -> some View {
        let label = KnowledgeResults.label(document, pages: results.pages(of: document))
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.mutedForeground)
            Image(systemName: "doc.text")
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
                .accessibilityHidden(true)
            Text(label)
                .font(.footnote)
                .foregroundStyle(Theme.foreground)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var passages: some View {
        let numbered = results.numberedPassages
        let shown = showAllPassages ? numbered : Array(numbered.prefix(Self.shownLimit))
        // One document: its row above already names it.
        let showsFilename = Set(numbered.map { $0.source.documentKey }).count > 1
        VStack(alignment: .leading, spacing: 8) {
            ForEach(shown) { item in
                PassageRow(number: item.number, source: item.source, showsFilename: showsFilename)
            }
            if shown.count < numbered.count {
                let rest = numbered.count - shown.count
                textButton("Show \(rest) more passage\(rest == 1 ? "" : "s")") { showAllPassages = true }
            }
        }
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.footnote.weight(.medium))
            .foregroundStyle(Theme.link)
            .buttonStyle(.plain)
    }
}

/// One passage: its number in the result the model got, where it is from,
/// and its text, cut to a few lines until asked for all of it.
private struct PassageRow: View {
    let number: Int
    let source: KnowledgeSource
    let showsFilename: Bool

    @State private var expanded = false

    var body: some View {
        let text = KnowledgeResults.passageText(source.text, filename: source.filename)
        let clampable = KnowledgeResults.needsClamp(text)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("#\(number)")
                    .monospacedDigit()
                    .accessibilityLabel("Passage \(number)")
                if showsFilename {
                    Text(source.filename)
                        .fontWeight(.medium)
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let page = source.page {
                    Text("p.\(page)")
                        .accessibilityLabel("Page \(page)")
                }
            }
            .font(.caption)
            .foregroundStyle(Theme.mutedForeground)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.foreground)
                .lineLimit(clampable && !expanded ? 4 : nil)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if clampable {
                Button(expanded ? "Show less" : "Show more") {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.link)
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 0.5)
        )
    }
}
