// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import WebKit

/// Which code blocks in a finished reply get a Preview button, as the web
/// app gives them a preview card or draws them: an `html` block, a complete
/// HTML document in a block with no language, and an SVG picture.
enum HTMLPreview {
    static func isPreviewable(language: String, code: String) -> Bool {
        if isSVG(language: language, code: code) { return true }
        switch language.lowercased() {
        case "html":
            return true
        case "":
            return isDocumentStart(code.drop(while: \.isWhitespace).prefix(256).lowercased())
        default:
            return false
        }
    }

    /// An `svg` block, or an `xml` or `html` block that starts with `<svg`,
    /// as the web app's `isSvgFence` tells them.
    static func isSVG(language: String, code: String) -> Bool {
        switch language.lowercased() {
        case "svg":
            return true
        case "xml", "html":
            let start = code.drop(while: \.isWhitespace).prefix(5).lowercased()
            return start.hasPrefix("<svg") || (start.hasPrefix("<?xml") && code.contains("<svg"))
        default:
            return false
        }
    }

    /// A page showing the picture whole on white, as the web app does. It is
    /// drawn as an image, so scripts in it never run.
    static func svgPage(_ svg: String) -> String {
        """
        <!doctype html><html><head>\
        <meta name="viewport" content="width=device-width, initial-scale=1">\
        <style>html,body{margin:0;height:100%;background:#fff}\
        body{display:flex;align-items:center;justify-content:center}\
        img{max-width:calc(100% - 32px);max-height:calc(100% - 32px)}</style>\
        </head><body><img alt="SVG preview" src="\(svgImageSource(svg))"></body></html>
        """
    }

    /// The picture as a `data:` URL for an `<img>`. An image must name the
    /// SVG namespaces, which models often leave out as HTML lets them.
    static func svgImageSource(_ svg: String) -> String {
        var svg = svg
        // As in the web app: an XML declaration after a blank line is an
        // error that leaves the image empty, and it is not needed.
        if let declaration = svg.range(of: #"^\s*<\?xml[^?]*\?>\s*"#, options: [.regularExpression, .caseInsensitive]) {
            svg.removeSubrange(declaration)
        }
        let missing = [
            (!svg.contains("xmlns="), " xmlns=\"http://www.w3.org/2000/svg\""),
            (svg.contains("xlink:") && !svg.contains("xmlns:xlink"), " xmlns:xlink=\"http://www.w3.org/1999/xlink\""),
        ]
        for (isMissing, attribute) in missing where isMissing {
            if let open = svg.range(of: "<svg", options: .caseInsensitive) {
                svg.insert(contentsOf: attribute, at: open.upperBound)
            }
        }
        return "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
    }

    /// The web app's download name for a page: its `<title>`, else the
    /// preview's title, as a short slug.
    static func fileName(for html: String, title: String) -> String {
        var text = title
        if let match = html.firstMatch(of: /(?i)<title[^>]*>([\s\S]*?)<\/title>/) {
            let inner = String(match.1).replacing(/<[^>]*>|&[#\w]+;/, with: " ")
            if !inner.allSatisfy(\.isWhitespace) { text = inner }
        }
        var slug = ""
        for scalar in text.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                slug.unicodeScalars.append(scalar)
            } else if !slug.isEmpty, slug.last != "-" {
                slug.append("-")
            }
        }
        if slug.last == "-" { slug.removeLast() }
        return "\(slug.isEmpty ? "page" : String(slug.prefix(48))).html"
    }

    /// `<!doctype html…` or `<html…`.
    private static func isDocumentStart(_ start: String) -> Bool {
        if start.hasPrefix("<!doctype") {
            let rest = start.dropFirst("<!doctype".count)
            guard rest.first?.isWhitespace == true else { return false }
            let name = rest.drop(while: \.isWhitespace)
            return name.hasPrefix("html") && !(name.dropFirst(4).first.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false)
        }
        guard start.hasPrefix("<html"), let next = start.dropFirst(5).first else { return false }
        return next == ">" || next.isWhitespace
    }

    /// Blocks every load from the network, as the web app's preview frame
    /// does by default; the page's own inline scripts, styles and `data:`
    /// images still work.
    private static let offlineRules = """
    [
      {"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "^about:"}, "action": {"type": "ignore-previous-rules"}},
      {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
      {"trigger": {"url-filter": "^blob:"}, "action": {"type": "ignore-previous-rules"}}
    ]
    """

    @MainActor private static var compiledRules: WKContentRuleList?

    @MainActor
    static func ruleList() async throws -> WKContentRuleList {
        if let compiledRules { return compiledRules }
        let compiled: WKContentRuleList? = try await WKContentRuleListStore.default()
            .compileContentRuleList(forIdentifier: "html-preview-offline", encodedContentRuleList: offlineRules)
        guard let compiled else { throw CocoaError(.featureUnsupported) }
        compiledRules = compiled
        return compiled
    }

    /// A page that sets no viewport is laid out at the screen's width
    /// rather than shrunk from a desktop's. The tag goes inside the head, or
    /// after the doctype, so the page keeps its rendering mode.
    static func fittingPhone(_ html: String) -> String {
        guard html.range(of: "name\\s*=\\s*[\"']?viewport", options: [.regularExpression, .caseInsensitive]) == nil
        else { return html }
        let tag = "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
        for opener in ["<head(\\s[^>]*)?>", "<html(\\s[^>]*)?>", "<!doctype[^>]*>"] {
            if let range = html.range(of: opener, options: [.regularExpression, .caseInsensitive]) {
                return html.replacingCharacters(in: range.upperBound..<range.upperBound, with: tag)
            }
        }
        return tag + html
    }

    /// The page runs with no origin to store under, so storage the page
    /// expects is kept in memory instead of throwing, as in the web app.
    static let memoryStorage = """
    (() => {
      for (const name of ["localStorage", "sessionStorage"]) {
        try { window[name].getItem("_"); continue; } catch (error) {}
        const data = new Map();
        const storage = {
          getItem: (key) => data.has(String(key)) ? data.get(String(key)) : null,
          setItem: (key, value) => { data.set(String(key), String(value)); },
          removeItem: (key) => { data.delete(String(key)); },
          clear: () => { data.clear(); },
          key: (index) => Array.from(data.keys())[index] ?? null,
          get length() { return data.size; },
        };
        try { Object.defineProperty(window, name, { configurable: true, value: storage }); } catch (error) {}
      }
    })();
    """
}

/// An HTML block from a reply, running in a sandboxed web view: scripts
/// on, nothing loaded from the network, no cookies or storage shared with
/// the app or kept afterwards, and links opened in the browser once the
/// reader agrees.
struct HTMLPreviewSheet: View {
    let html: String
    var title = "HTML preview"
    /// Offers Copy HTML and Share as file; off for a page built around a picture.
    var exportsHTML = true
    /// The shared file's name, else one made as the web app names a download.
    var fileName: String?

    @Environment(\.dismiss) private var dismiss
    @State private var rules: WKContentRuleList?
    @State private var failed = false
    /// A link the page wants to open, waiting for the reader's answer.
    @State private var pendingLink: URL?
    /// After a declined link the page is not heard for a moment, so a page
    /// that keeps asking cannot keep the reader from reaching Done.
    @State private var quietUntil = Date.distantPast

    var body: some View {
        NavigationStack {
            Group {
                if let rules {
                    SandboxedHTMLView(html: html, rules: rules, onOpenLink: ask)
                        .ignoresSafeArea(edges: .bottom)
                } else if failed {
                    ContentUnavailableView("Preview unavailable", systemImage: "exclamationmark.triangle")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if exportsHTML {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Copy HTML", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = html
                                Haptics.tap()
                            }
                            // The share sheet's Save to Files keeps it as a page.
                            Button("Share as file", systemImage: "square.and.arrow.up") {
                                TableShare.present(html, named: fileName ?? HTMLPreview.fileName(for: html, title: title))
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Page options")
                    }
                }
            }
            // A page's script can click a link by itself, so leaving the app
            // always takes the reader's answer, with the site named.
            .alert(
                "Open \(pendingLink?.host() ?? "this site")?",
                isPresented: Binding(get: { pendingLink != nil }, set: { if !$0 { pendingLink = nil } }),
                presenting: pendingLink
            ) { url in
                Button("Open") { UIApplication.shared.open(url) }
                Button("Cancel", role: .cancel) { quietUntil = .now.addingTimeInterval(2) }
            } message: { _ in
                Text("The preview wants to open this site in your browser.")
            }
        }
        .task {
            do {
                rules = try await HTMLPreview.ruleList()
            } catch {
                failed = true
            }
        }
    }

    private func ask(_ url: URL) {
        guard pendingLink == nil, Date.now >= quietUntil,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        pendingLink = url
    }
}

private struct SandboxedHTMLView: UIViewRepresentable {
    let html: String
    let rules: WKContentRuleList
    let onOpenLink: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onOpenLink: onOpenLink) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        // An iPad would otherwise lay the page out at desktop width and
        // shrink it to fit the sheet.
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.allowsInlineMediaPlayback = true
        configuration.userContentController.add(rules)
        configuration.userContentController.addUserScript(WKUserScript(
            source: HTMLPreview.memoryStorage, injectionTime: .atDocumentStart, forMainFrameOnly: false
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsLinkPreview = false
        webView.loadHTMLString(HTMLPreview.fittingPhone(html), baseURL: nil)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onOpenLink = onOpenLink
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var onOpenLink: (URL) -> Void

        init(onOpenLink: @escaping (URL) -> Void) {
            self.onOpenLink = onOpenLink
        }

        /// Only the page itself and the frames it builds from its own
        /// content load inside the preview. An activated web link is offered
        /// to the browser; any other navigation is refused.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            let url = navigationAction.request.url
            let scheme = url?.scheme?.lowercased() ?? ""
            if ["about", "data", "blob"].contains(scheme) {
                decisionHandler(.allow)
                return
            }
            if navigationAction.navigationType == .linkActivated, let url { onOpenLink(url) }
            decisionHandler(.cancel)
        }

        /// `target="_blank"` links are offered to the browser; pages the
        /// script opens on its own are refused.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                onOpenLink(url)
            }
            return nil
        }
    }
}
