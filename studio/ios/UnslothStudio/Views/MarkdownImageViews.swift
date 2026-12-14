// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// A picture a web search returned, as the reply's `web_search` result lists it.
struct SearchImage: Equatable {
    var id: String
    var title: String
    var domain: String
    /// What the picture was searched for, when the model asked for it by name.
    var subject: String?
    /// The page the picture is on.
    var page: URL?
}

extension ToolCall {
    /// The pictures a web search returned, in order.
    var searchImages: [SearchImage] {
        guard name == "web_search", let stored = resultObject, ToolEnvelope.isSearchImagesResult(stored) else { return [] }
        var seen: Set<String> = []
        return stored["webImages"].array.compactMap { entry in
            guard let id = entry["id"].string, seen.insert(id).inserted else { return nil }
            return SearchImage(
                id: id, title: entry["title"].string ?? "", domain: entry["domain"].string ?? "",
                subject: entry["subject"].string, page: Self.webPage(entry["source"].string)
            )
        }
    }

    private static func webPage(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host() != nil else { return nil }
        return url
    }
}

extension ChatMessage {
    /// The pictures this reply's web searches returned, in order. Only these
    /// tokens are drawn: one the model made up shows nothing, as on the web.
    var searchImageList: [SearchImage] {
        var images: [SearchImage] = []
        var seen: Set<String> = []
        for case .toolCall(let call) in parts {
            images += call.searchImages.filter { seen.insert($0.id).inserted }
        }
        return images
    }

    /// Each text part of a finished reply as it is drawn: with the pictures
    /// asked for by subject placed under their first mention. Only parts
    /// that change are listed.
    fileprivate func placedTexts(_ pictures: [SearchImage]) -> [String: String] {
        guard !isStreaming, pictures.contains(where: { $0.subject != nil }) else { return [:] }
        let texts = parts.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }
        var placed: [String: String] = [:]
        var seen: Set<String> = []
        // A part repeated word for word is drawn as its first copy is.
        for (text, shown) in zip(texts, SubjectImages.place(in: texts, pictures: pictures))
        where seen.insert(text).inserted && shown != text {
            placed[text] = shown
        }
        return placed
    }
}

/// What the pictures in a reply's text are resolved against.
struct ReplyImageContext: Equatable {
    var messageID: String
    var threadID: String
    var searchImages: [String: SearchImage]
    /// Text parts with pictures placed by subject, keyed by the part's text.
    var placedTexts: [String: String]
}

private struct ReplyImageContextKey: EnvironmentKey {
    static let defaultValue: ReplyImageContext? = nil
}

extension EnvironmentValues {
    var replyImageContext: ReplyImageContext? {
        get { self[ReplyImageContextKey.self] }
        set { self[ReplyImageContextKey.self] = newValue }
    }
}

extension View {
    /// Lets the Markdown of `message` draw its search pictures and the
    /// images it names in the chat's sandbox.
    func replyImages(of message: ChatMessage) -> some View {
        let pictures = message.searchImageList
        return environment(\.replyImageContext, ReplyImageContext(
            messageID: message.id, threadID: message.threadID,
            searchImages: Dictionary(pictures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            placedTexts: message.placedTexts(pictures)
        ))
    }
}

// MARK: - Views

/// A picture block in a reply.
struct MarkdownImageView: View {
    let image: MarkdownImage

    @Environment(AppModel.self) private var app
    @Environment(\.replyImageContext) private var context

    var body: some View {
        switch image {
        case .search(let id):
            if let context, let entry = context.searchImages[id] {
                SearchImageCard(entry: entry, messageID: context.messageID)
            }
        case .link(let alt, let source):
            if let context,
               let resolved = MarkdownImageSource.resolve(source, session: app.chat.sandboxSessionID(for: context.threadID)) {
                ReplyImage(
                    source: .tool(resolved), cacheKey: context.messageID, label: alt.isEmpty ? "Image" : alt
                ) { phase in
                    switch phase {
                    case .loaded(let picture):
                        Image(uiImage: picture)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .frame(maxWidth: picture.size.width, maxHeight: 360, alignment: .leading)
                    case .loading:
                        Placeholder()
                    case .failed:
                        AltText(alt)
                    }
                }
            } else {
                AltText(alt)
            }
        }
    }
}

/// A search picture as the web app shows it: the picture over its page's
/// title and site.
private struct SearchImageCard: View {
    let entry: SearchImage
    let messageID: String

    var body: some View {
        ReplyImage(
            source: .search(entry.id), cacheKey: messageID,
            label: entry.title.isEmpty ? (entry.domain.isEmpty ? "Image" : entry.domain) : entry.title, sourcePage: entry.page
        ) { phase in
            switch phase {
            case .loaded(let picture):
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(height: 160)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            Image(uiImage: picture)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipped()
                    VStack(alignment: .leading, spacing: 2) {
                        if !entry.title.isEmpty {
                            Text(entry.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Theme.foreground)
                        }
                        if !entry.domain.isEmpty {
                            Text(entry.domain)
                                .font(.caption2)
                                .foregroundStyle(Theme.mutedForeground)
                        }
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                }
                .frame(maxWidth: 320, alignment: .leading)
                .background(Theme.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 0.5)
                )
            case .loading:
                Placeholder()
                    .frame(maxWidth: 320)
            case .failed:
                // A picture the server no longer has is left out, as on the web.
                EmptyView()
            }
        }
    }
}

/// A web search's pictures as small squares in its tool card, as the web
/// app's strip shows them. A picture the server no longer has is left out.
struct SearchImageStrip: View {
    let images: [SearchImage]

    private static let side: CGFloat = 64

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(images, id: \.id) { entry in
                    ReplyImage(
                        source: .search(entry.id), cacheKey: entry.id,
                        label: entry.title.isEmpty ? (entry.domain.isEmpty ? "Image" : entry.domain) : entry.title,
                        sourcePage: entry.page
                    ) { phase in
                        switch phase {
                        case .loaded(let picture):
                            Image(uiImage: picture)
                                .resizable()
                                .scaledToFill()
                                .frame(width: Self.side, height: Self.side)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                // A filled picture spills past its square; only the square takes taps.
                                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Theme.border, lineWidth: 0.5)
                                )
                        case .loading:
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Theme.secondary)
                                .frame(width: Self.side, height: Self.side)
                                .accessibilityHidden(true)
                        case .failed:
                            EmptyView()
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Images")
    }
}

private struct Placeholder: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Theme.secondary)
            .frame(height: 160)
            .overlay { ProgressView() }
            .accessibilityHidden(true)
    }
}

/// What stands in for an image that is not drawn: its description, if any.
private struct AltText: View {
    let alt: String

    init(_ alt: String) {
        self.alt = alt
    }

    var body: some View {
        if !alt.isEmpty {
            Label(alt, systemImage: "photo")
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
        }
    }
}

private enum ReplyImageSource: Hashable {
    case tool(ToolImage)
    case search(String)
}

private enum ReplyImagePhase {
    case loading
    case loaded(UIImage)
    case failed
}

/// Loads an image with the session's credentials and draws it through
/// `content`; tapping a loaded image opens it full screen.
private struct ReplyImage<Content: View>: View {
    let source: ReplyImageSource
    /// Tool images are kept per message, like per call under a tool card.
    let cacheKey: String
    let label: String
    var sourcePage: URL?
    let content: (ReplyImagePhase) -> Content

    @Environment(AppModel.self) private var app
    @Environment(\.replyPictureGallery) private var gallery
    @State private var phase: ReplyImagePhase
    @State private var viewing = false

    init(
        source: ReplyImageSource, cacheKey: String, label: String, sourcePage: URL? = nil,
        @ViewBuilder content: @escaping (ReplyImagePhase) -> Content
    ) {
        self.source = source
        self.cacheKey = cacheKey
        self.label = label
        self.sourcePage = sourcePage
        self.content = content
        // A picture already fetched is drawn at once, so a row scrolled back
        // into view keeps its height.
        _phase = State(initialValue: Self.cached(source, cacheKey: cacheKey).map(ReplyImagePhase.loaded) ?? .loading)
    }

    var body: some View {
        Group {
            if case .loaded(let picture) = phase {
                Button {
                    if let gallery { gallery(self.picture) } else { viewing = true }
                } label: {
                    content(phase)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isImage)
                .fullScreenCover(isPresented: $viewing) {
                    ToolImageViewer(image: picture, name: label, sourcePage: sourcePage)
                }
            } else {
                content(phase)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: source) { await load() }
        .presentsOverChat(viewing)
        .inReplyGallery(isLoaded ? picture : nil)
    }

    private var isLoaded: Bool {
        if case .loaded = phase { return true }
        return false
    }

    private var picture: ReplyPicture {
        switch source {
        case .tool(let image): return ReplyPicture(source: .tool(image, cacheKey: cacheKey), name: label)
        case .search(let id): return ReplyPicture(source: .search(id), name: label, sourcePage: sourcePage)
        }
    }

    private func load() async {
        if let cached = Self.cached(source, cacheKey: cacheKey) {
            phase = .loaded(cached)
            return
        }
        phase = .loading
        do {
            let picture: UIImage
            switch source {
            case .tool(let image):
                picture = try await ToolImageLoader.load(image, call: cacheKey, api: app.chat.api)
            case .search(let id):
                picture = try await SearchImageLoader.load(id, api: app.chat.api)
            }
            guard !Task.isCancelled else { return }
            phase = .loaded(picture)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            phase = .failed
        }
    }

    private static func cached(_ source: ReplyImageSource, cacheKey: String) -> UIImage? {
        switch source {
        case .tool(let image): return ToolImageLoader.cached(image, call: cacheKey)
        case .search(let id): return SearchImageLoader.cached(id)
        }
    }
}

/// Fetches the server's copy of a search picture
/// (`GET /api/inference/search-images/{id}`).
enum SearchImageLoader {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    private struct Unreadable: Error {}

    static func cached(_ id: String) -> UIImage? {
        cache.object(forKey: id as NSString)
    }

    static func load(_ id: String, api: APIClient) async throws -> UIImage {
        let data = try await api.data("/api/inference/search-images/\(id)")
        guard let decoded = UIImage(data: data) else { throw Unreadable() }
        let prepared = await decoded.byPreparingForDisplay() ?? decoded
        cache.setObject(prepared, forKey: id as NSString, cost: data.count)
        return prepared
    }
}
