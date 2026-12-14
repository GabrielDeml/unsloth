// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import WebKit

/// Which code blocks in a finished reply get a Preview button, as the web
/// app gives them a preview card: an `html` block that is not an SVG, and a
/// complete HTML document in a block with no language.
enum HTMLPreview {
    static func isPreviewable(language: String, code: String) -> Bool {
        let start = code.drop(while: \.isWhitespace).prefix(256).lowercased()
        switch language.lowercased() {
        case "html":
            return !(start.hasPrefix("<svg") || (start.hasPrefix("<?xml") && code.contains("<svg")))
        case "":
            return isDocumentStart(start)
        default:
            return false
        }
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
            .navigationTitle("HTML preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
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
