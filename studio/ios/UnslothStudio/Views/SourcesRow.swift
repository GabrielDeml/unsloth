// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SafariServices
import SwiftUI
import UIKit

/// The pages a reply drew on, as a row of chips under it. A chip opens the
/// page in an in-app browser.
struct SourcesRow: View {
    let sources: [SourceLink]

    @State private var opened: SourceLink?
    @Environment(\.openURL) private var openURL

    /// One chip per page, in the order the reply found them.
    private var unique: [SourceLink] {
        var seen = Set<String>()
        return sources.filter { seen.insert($0.url.absoluteString).inserted }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(unique, id: \.url) { source in
                    Button {
                        opened = source
                    } label: {
                        SourceChip(source: source)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(source.title.isEmpty ? source.site : source.title), \(source.site)")
                    .accessibilityHint("Opens the page")
                    .contextMenu {
                        Button("Open in Safari", systemImage: "safari") { openURL(source.url) }
                        Button("Copy link", systemImage: "doc.on.doc") { UIPasteboard.general.url = source.url }
                        ShareLink(item: source.url) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sources")
        .fullScreenCover(item: $opened) { source in
            SourceBrowser(url: source.url) { opened = nil }
                .ignoresSafeArea()
        }
        .presentsOverChat(opened != nil)
    }
}

private struct SourceChip: View {
    let source: SourceLink

    var body: some View {
        HStack(spacing: 8) {
            Text(String(source.site.first ?? "•").uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(Theme.iconForeground)
                .frame(width: 20, height: 20)
                .background(Theme.accent, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(source.title.isEmpty ? source.site : source.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                Text(source.site)
                    .font(.caption2)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: 200, alignment: .leading)
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .background(Theme.secondary, in: Capsule())
    }
}

/// Safari's in-app browser, closed by its own Done button.
private struct SourceBrowser: UIViewControllerRepresentable {
    let url: URL
    let onDone: () -> Void

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(Theme.link)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let onDone: () -> Void

        init(onDone: @escaping () -> Void) {
            self.onDone = onDone
        }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            onDone()
        }
    }
}
