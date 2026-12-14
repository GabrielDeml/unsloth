// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import QuickLook
import SwiftUI

/// What a document search found, as the web card shows it: how many
/// passages from how many documents, each document with the pages it was
/// cited at, and the passages themselves behind a disclosure. A document
/// the server names by id opens in Quick Look.
struct KnowledgeSourcesView: View {
    @Environment(AppModel.self) private var app
    let results: KnowledgeResults

    @State private var download: Task<Void, Never>?
    /// Which row's document is downloading.
    @State private var opening: String?
    @State private var preview: URL?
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
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in
            if new == nil, let old { KnowledgeDocumentDownloads.discard(old) }
        }
        .onDisappear { download?.cancel() }
        .presentsOverChat(preview != nil)
    }

    private func open(_ source: KnowledgeSource, page: Int?, row: String) {
        guard download == nil else { return }
        let chat = app.chat
        opening = row
        download = Task {
            defer {
                download = nil
                opening = nil
            }
            preview = await KnowledgeDocumentDownloads.open(source, page: page, for: chat)
        }
    }

    private func summary(passages: Int, documents: Int) -> String {
        "\(passages) passage\(passages == 1 ? "" : "s") from \(documents) document\(documents == 1 ? "" : "s")"
    }

    @ViewBuilder
    private func documentRow(_ document: KnowledgeSource, number: Int) -> some View {
        let pages = results.pages(of: document)
        let row = "document-\(document.documentKey)"
        let content = HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.mutedForeground)
            if opening == row {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "doc.text")
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
                    .accessibilityHidden(true)
            }
            Text(KnowledgeResults.label(document, pages: pages))
                .font(.footnote)
                .foregroundStyle(document.documentID == nil ? Theme.foreground : Theme.link)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        if document.documentID == nil {
            content.accessibilityElement(children: .combine)
        } else {
            // Opens at the first cited page, as the web card does.
            Button { open(document, page: pages.first ?? document.page, row: row) } label: {
                content.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(opening == row ? "Opening" : "")
            .accessibilityHint("Opens the document")
        }
    }

    @ViewBuilder
    private var passages: some View {
        let numbered = results.numberedPassages
        let shown = showAllPassages ? numbered : Array(numbered.prefix(Self.shownLimit))
        // One document: its row above already names it.
        let showsFilename = Set(numbered.map { $0.source.documentKey }).count > 1
        VStack(alignment: .leading, spacing: 8) {
            ForEach(shown) { item in
                let row = "passage-\(item.number)"
                PassageRow(
                    number: item.number, source: item.source, showsFilename: showsFilename,
                    isOpening: opening == row,
                    open: item.source.documentID == nil ? nil : { open(item.source, page: item.source.page, row: row) }
                )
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
    let isOpening: Bool
    let open: (() -> Void)?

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
                if let open {
                    Button(source.page.map { "Open at p.\($0)" } ?? "Open document", action: open)
                        .fontWeight(.medium)
                        .foregroundStyle(Theme.link)
                        .buttonStyle(.plain)
                        .fixedSize()
                        .accessibilityLabel(source.page.map { "Open at page \($0)" } ?? "Open document")
                    if isOpening {
                        ProgressView().controlSize(.mini)
                    }
                } else if let page = source.page {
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
