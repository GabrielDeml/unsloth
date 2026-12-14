// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// A picture drawn in a reply, as the full-screen viewer pages through them.
struct ReplyPicture: Identifiable, Equatable {
    enum Source: Equatable {
        /// A `data:` or web address, as an image part of a reply carries it.
        case address(String)
        case tool(ToolImage, cacheKey: String)
        case search(String)
    }

    var source: Source
    var name: String
    /// The page a search picture came from.
    var sourcePage: URL?
    /// Set on a picture OpenAI made in the open chat, which can be changed.
    var imageEdit: ImageEditReference?

    /// The same picture drawn twice in a reply (under a tool card and in
    /// the text) is one page.
    var id: String {
        switch source {
        case .address(let address): return "address-\(address.utf8.count)-\(address.suffix(48))"
        case .tool(let image, _): return "tool-\(image.id)"
        case .search(let id): return "search-\(id)"
        }
    }

    private struct Unreadable: Error {}

    func load(api: APIClient) async throws -> UIImage {
        switch source {
        case .address(let address):
            guard let image = await MessageImageViewer.fullImage(address) else { throw Unreadable() }
            return image
        case .tool(let image, let key):
            if let cached = ToolImageLoader.cached(image, call: key) { return cached }
            return try await ToolImageLoader.load(image, call: key, api: api)
        case .search(let id):
            if let cached = SearchImageLoader.cached(id) { return cached }
            return try await SearchImageLoader.load(id, api: api)
        }
    }
}

/// The pictures inside a reply, in the order they are drawn.
private struct ReplyPicturesKey: PreferenceKey {
    static let defaultValue: [ReplyPicture] = []

    static func reduce(value: inout [ReplyPicture], nextValue: () -> [ReplyPicture]) {
        value.append(contentsOf: nextValue())
    }
}

/// Opens a picture with the rest of its reply's pictures. Always equal, so
/// the new closure each reply update makes does not redraw its pictures.
struct ReplyPictureGallery: Equatable {
    let open: (ReplyPicture) -> Void

    func callAsFunction(_ picture: ReplyPicture) { open(picture) }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct ReplyPictureGalleryKey: EnvironmentKey {
    static let defaultValue: ReplyPictureGallery? = nil
}

extension EnvironmentValues {
    /// Set inside a reply; a picture elsewhere opens on its own.
    var replyPictureGallery: ReplyPictureGallery? {
        get { self[ReplyPictureGalleryKey.self] }
        set { self[ReplyPictureGalleryKey.self] = newValue }
    }
}

extension View {
    /// Counts `picture` among its reply's pictures, when there is one.
    func inReplyGallery(_ picture: ReplyPicture?) -> some View {
        transformPreference(ReplyPicturesKey.self) { if let picture { $0.append(picture) } }
    }

    /// A picture tapped inside this view opens full screen with the other
    /// pictures drawn in it, to swipe between, as the web app's viewer does.
    func replyPictureGallery() -> some View {
        modifier(ReplyPictureGalleryModifier())
    }
}

private struct ReplyPictureGalleryModifier: ViewModifier {
    @State private var pictures: [ReplyPicture] = []
    @State private var viewing: ReplyPicture?

    func body(content: Content) -> some View {
        content
            .environment(\.replyPictureGallery, ReplyPictureGallery { viewing = $0 })
            .onPreferenceChange(ReplyPicturesKey.self) { found in
                var seen = Set<String>()
                pictures = found.filter { seen.insert($0.id).inserted }
            }
            // Large `data:` pictures go no further up the screen.
            .transformPreference(ReplyPicturesKey.self) { $0 = [] }
            .fullScreenCover(item: $viewing) { start in
                ReplyPictureViewer(
                    // The tapped copy: a later call can write over a file,
                    // and each call keeps its own version of it.
                    pictures: pictures.contains { $0.id == start.id }
                        ? pictures.map { $0.id == start.id ? start : $0 } : [start],
                    selection: start.id
                )
            }
            .presentsOverChat(viewing != nil)
    }
}

/// A reply's pictures full screen: swipe, or use the arrows, to move
/// between them. Each zooms and shares on its own.
struct ReplyPictureViewer: View {
    let pictures: [ReplyPicture]
    @State var selection: String

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var images: [String: UIImage] = [:]
    @State private var failed: Set<String> = []

    private var index: Int { pictures.firstIndex { $0.id == selection } ?? 0 }

    var body: some View {
        let current = pictures[index]
        NavigationStack {
            TabView(selection: $selection) {
                ForEach(pictures) { picture in
                    page(picture).tag(picture.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // Full-size pictures are large: only those beside the one shown are kept.
            .onChange(of: selection) {
                images = images.filter { isNear($0.key) }
            }
            .ignoresSafeArea(edges: .bottom)
            .background(Theme.background)
            .navigationTitle(current.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if let edit = current.imageEdit {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit") {
                            app.chat.editImage(edit)
                            dismiss()
                        }
                        .accessibilityHint("Your next message describes the change")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if let image = images[current.id] {
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview(current.name, image: Image(uiImage: image))
                        ) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Share")
                    }
                }
                if pictures.count > 1 || current.sourcePage != nil {
                    ToolbarItemGroup(placement: .bottomBar) { bottomBar(current) }
                }
            }
        }
    }

    @ViewBuilder
    private func page(_ picture: ReplyPicture) -> some View {
        Group {
            if let image = images[picture.id] {
                ZoomableImage(image: image)
            } else if failed.contains(picture.id) {
                ContentUnavailableView("Couldn't open the image", systemImage: "photo")
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: isNear(picture.id)) {
            if isNear(picture.id) { await load(picture) }
        }
    }

    private func isNear(_ id: String) -> Bool {
        guard let position = pictures.firstIndex(where: { $0.id == id }) else { return false }
        return abs(position - index) <= 1
    }

    @ViewBuilder
    private func bottomBar(_ current: ReplyPicture) -> some View {
        if pictures.count > 1 {
            Button("Previous", systemImage: "chevron.left") { move(by: -1) }
                .disabled(index == 0)
            Spacer()
        }
        if let sourcePage = current.sourcePage {
            Button("Open source page", systemImage: "safari") { openURL(sourcePage) }
                .labelStyle(.titleAndIcon)
        } else {
            Text("\(index + 1) of \(pictures.count)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.mutedForeground)
        }
        if pictures.count > 1 {
            Spacer()
            Button("Next", systemImage: "chevron.right") { move(by: 1) }
                .disabled(index == pictures.count - 1)
        }
    }

    private func move(by step: Int) {
        let next = index + step
        guard pictures.indices.contains(next) else { return }
        withAnimation { selection = pictures[next].id }
    }

    private func load(_ picture: ReplyPicture) async {
        guard images[picture.id] == nil else { return }
        failed.remove(picture.id)
        do {
            let image = try await picture.load(api: app.chat.api)
            images[picture.id] = image
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            failed.insert(picture.id)
        }
    }
}
