// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import WebKit

/// The picture of an SVG code block, shown under the block as the web app
/// does. It takes a fixed height from the start, empty until the picture is
/// drawn, so a chat never moves while pictures appear in it. The picture is
/// drawn only once the block is on screen, and kept.
struct SVGPictureView: View {
    let source: String
    let onOpen: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var drawn: SVGPicture?
    @State private var isOnScreen = false

    static let height: CGFloat = 200
    static let padding: CGFloat = 12

    init(source: String, onOpen: @escaping () -> Void) {
        self.source = source
        self.onOpen = onOpen
        _drawn = State(initialValue: SVGPicture.cached(source))
    }

    var body: some View {
        // A picture that could not be drawn is left out; the Preview stays.
        if drawn == nil || drawn?.image != nil {
            Group {
                if let image = drawn?.image {
                    Button(action: onOpen) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(Self.padding)
                            .background(Color.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("SVG picture")
                    .accessibilityAddTraits(.isImage)
                } else {
                    Theme.secondary
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 0.5)
            )
            // The chat lays out every row, not only those on screen.
            .onGeometryChange(for: Bool.self) { proxy in
                guard let visible = proxy.bounds(of: .scrollView) else { return true }
                return visible.intersects(proxy.frame(in: .local))
            } action: { isOnScreen = $0 }
            .task(id: isOnScreen) {
                guard isOnScreen, drawn == nil else { return }
                if let picture = await SVGPictureRenderer.shared.picture(for: source, scale: displayScale) {
                    drawn = picture
                }
            }
        }
    }
}

/// What drawing an SVG block came to, kept by the block's source: the
/// picture, or nil when it could not be drawn.
final class SVGPicture {
    let image: UIImage?

    init(_ image: UIImage?) {
        self.image = image
    }

    /// Longer sources keep only the Preview button.
    static let longestSource = 100_000

    /// What makes the web app leave out its picture (`UNSAFE_SVG_RE`).
    private static let unsafe = #"<script[\s>]|on\w+\s*=|javascript:|<foreignObject[\s>]|<iframe[\s>]|<embed[\s>]|<object[\s>]"#

    static func canDraw(language: String, code: String) -> Bool {
        code.utf8.count <= longestSource && HTMLPreview.isSVG(language: language, code: code)
            && code.range(of: unsafe, options: [.regularExpression, .caseInsensitive]) == nil
    }

    private static let cache: NSCache<NSString, SVGPicture> = {
        let cache = NSCache<NSString, SVGPicture>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 200
        return cache
    }()

    static func cached(_ source: String) -> SVGPicture? {
        cache.object(forKey: source as NSString)
    }

    static func store(_ picture: SVGPicture, for source: String) {
        let pixels = picture.image?.cgImage.map { $0.width * $0.height * 4 } ?? 0
        cache.setObject(picture, forKey: source as NSString, cost: pixels)
    }
}

/// Draws SVG pictures one at a time in a single web view that is never on
/// screen and is shared by every block. As in the Preview, the picture is
/// an `<img>` from a `data:` URL, so its scripts never run, in a web view
/// with no network, no stored data and none of the app's sign-in. The page
/// draws the image onto a canvas and hands back a PNG, so nothing depends
/// on the web view being in a window.
@MainActor
final class SVGPictureRenderer: NSObject, WKNavigationDelegate {
    static let shared = SVGPictureRenderer()

    private var webView: WKWebView?
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var onLoad: (@MainActor (Bool) -> Void)?

    /// The drawing's longest side, in pixels.
    private static let largestSide = 1536
    /// A picture that takes longer is given up on, and the web view replaced.
    private static let timeLimit: Duration = .seconds(5)

    private static let drawing = """
    const image = new Image();
    await new Promise((resolve, reject) => {
      image.onload = resolve;
      image.onerror = reject;
      image.src = source;
    });
    const width = image.naturalWidth, height = image.naturalHeight;
    if (!width || !height) return null;
    const ratio = Math.min(scale, scale * shownHeight / height, largestSide / Math.max(width, height));
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1, Math.round(width * ratio));
    canvas.height = Math.max(1, Math.round(height * ratio));
    const context = canvas.getContext("2d");
    context.fillStyle = "#fff";
    context.fillRect(0, 0, canvas.width, canvas.height);
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    return [canvas.toDataURL("image/png"), canvas.width / width];
    """

    /// The block's picture, drawn after the ones asked for before it. Nil
    /// when the asking view went away before its turn came.
    func picture(for source: String, scale: CGFloat) async -> SVGPicture? {
        if let cached = SVGPicture.cached(source) { return cached }
        if isBusy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            isBusy = true
        }
        defer {
            if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() }
        }
        if let cached = SVGPicture.cached(source) { return cached }
        guard !Task.isCancelled else { return nil }
        let picture = SVGPicture(await draw(source, scale: scale))
        SVGPicture.store(picture, for: source)
        return picture
    }

    private func draw(_ source: String, scale: CGFloat) async -> UIImage? {
        guard let webView = await loadedWebView() else { return nil }
        let arguments: [String: Any] = [
            "source": HTMLPreview.svgImageSource(source),
            "scale": Double(min(max(scale, 1), 3)),
            "largestSide": Self.largestSide,
            // Drawn no larger than the card shows it.
            "shownHeight": Double(SVGPictureView.height - 2 * SVGPictureView.padding),
        ]
        let image: UIImage? = await within(or: nil) { done in
            webView.callAsyncJavaScript(Self.drawing, arguments: arguments, in: nil, in: .defaultClient) { result in
                done(Self.image(from: try? result.get()))
            }
        }
        guard let image else {
            // A picture that never loaded may have left the page stuck.
            self.webView = nil
            return nil
        }
        return await image.byPreparingForDisplay() ?? image
    }

    private func loadedWebView() async -> WKWebView? {
        if let webView { return webView }
        guard let rules = try? await HTMLPreview.ruleList() else { return nil }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // The app's own drawing script still runs.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.add(rules)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        webView.navigationDelegate = self
        let loaded = await within(or: false) { done in
            onLoad = done
            webView.loadHTMLString("<!doctype html><title></title>", baseURL: nil)
        }
        onLoad = nil
        guard loaded else { return nil }
        self.webView = webView
        return webView
    }

    /// Waits for `start` to call back, or for the time limit to pass.
    private func within<Value>(or fallback: Value, _ start: (@escaping @MainActor (Value) -> Void) -> Void) async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            let once = ResumeOnce(continuation)
            start { once.resume($0) }
            Task {
                try? await Task.sleep(for: Self.timeLimit)
                once.resume(fallback)
            }
        }
    }

    private static func image(from result: Any?) -> UIImage? {
        guard let values = result as? [Any], values.count == 2,
              let url = values[0] as? String, let scale = values[1] as? Double, scale > 0,
              let comma = url.firstIndex(of: ","),
              let data = Data(base64Encoded: String(url[url.index(after: comma)...]))
        else { return nil }
        return UIImage(data: data, scale: scale)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onLoad?(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onLoad?(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        onLoad?(false)
    }

    /// Only the blank page the pictures are drawn in ever loads.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(navigationAction.request.url?.scheme?.lowercased() == "about" ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === self.webView { self.webView = nil }
    }
}

@MainActor
private final class ResumeOnce<Value> {
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
