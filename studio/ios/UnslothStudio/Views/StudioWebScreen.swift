// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import WebKit

/// The complete Studio web app inside the phone app, for everything the
/// native chat does not cover yet (training, image and audio tools, the model
/// hub, projects, server settings). It shares the Cloudflare Access session
/// with the native side and is handed its own Studio session at sign-in, so it
/// opens without asking for the password again.
struct StudioWebScreen: View {
    let server: URL
    let api: APIClient
    /// A chat to open instead of the web app's home page.
    var threadID: String?

    @Environment(\.dismiss) private var dismiss
    @State private var model = StudioWebModel()
    /// The web view is built once the parked session has been renewed: its
    /// hand-off script is fixed when it is created.
    @State private var isPrepared = false
    @State private var session: APIClient.WebSession?

    var body: some View {
        NavigationStack {
            Group {
                if isPrepared {
                    StudioWebView(server: server, api: api, model: model, session: session, threadID: threadID)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.background)
                }
            }
            .overlay(alignment: .top) {
                if model.isLoading {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(Theme.primary)
                }
            }
            .navigationTitle("Unsloth Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        model.webView?.goBack()
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .disabled(!model.canGoBack)
                    .accessibilityLabel("Back")

                    Button {
                        model.webView?.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Reload")
                }
            }
        }
        .task {
            session = await api.beginWebHandoff()
            isPrepared = true
        }
        .onDisappear {
            Task { await api.endWebHandoff() }
        }
    }
}

@Observable
final class StudioWebModel {
    var isLoading = false
    var progress: Double = 0
    var canGoBack = false
    weak var webView: WKWebView?
}

/// The web app's sign-in lives in the web view's local storage.
enum StudioWebSession {
    static let handoffMessage = "unslothSession"

    /// Forgets everything the web app kept on this device (sign out, session
    /// expiry, a new sign-in, server change): its stored sign-in, and the
    /// account's data in IndexedDB, caches and cookies, which the next account
    /// would otherwise open. The Access cookies are among them; the web view
    /// gets them again from the native side each time it opens.
    @MainActor
    static func clear() async {
        await WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        )
    }

    /// Runs before the web app boots and stores the session minted for it,
    /// with the account marker the web app's own login writes
    /// (`account:<id>:<username>`), which names its per-account stores.
    /// Limited to the server's own origin, so no other page sees the tokens,
    /// and to once per web view, because the web app rotates the pair itself.
    /// The page compares origins, so case, default ports and IPv6 brackets in
    /// the stored address do not matter.
    static func handoffScript(server: URL, session: APIClient.WebSession) -> WKUserScript? {
        let values = [server.absoluteString, session.access, session.refresh, session.accountID ?? ""]
        guard let data = try? JSONSerialization.data(withJSONObject: values),
              let json = String(data: data, encoding: .utf8) else { return nil }
        let source = """
        (function () {
          var v = \(json);
          try {
            if (location.origin !== new URL(v[0]).origin) return;
            if (sessionStorage.getItem('unsloth_ios_handoff')) return;
            sessionStorage.setItem('unsloth_ios_handoff', '1');
            localStorage.setItem('unsloth_auth_token', v[1]);
            localStorage.setItem('unsloth_auth_refresh_token', v[2]);
            localStorage.removeItem('unsloth_auth_must_change_password');
            localStorage.setItem('unsloth_auth_session_mark', Date.now() + '.' + Math.random());
            try {
              var claims = JSON.parse(atob(v[1].split('.')[1].replace(/-/g, '+').replace(/_/g, '/')));
              var name = typeof claims.sub === 'string' ? claims.sub.trim().toLowerCase() : '';
              if (name) {
                localStorage.setItem('unsloth.browser-account.v1', v[3] ? 'account:' + v[3] + ':' + name : name);
              }
            } catch (e) {}
            window.webkit.messageHandlers.\(handoffMessage).postMessage('stored');
          } catch (e) {}
        })();
        """
        return WKUserScript(
            source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient
        )
    }
}

private struct StudioWebView: UIViewRepresentable {
    let server: URL
    let api: APIClient
    let model: StudioWebModel
    let session: APIClient.WebSession?
    let threadID: String?

    /// The web app's address for one chat is `/chat?thread=<id>`.
    private var startURL: URL {
        guard let threadID else { return server }
        return server.appending(path: "chat").appending(queryItems: [URLQueryItem(name: "thread", value: threadID)])
    }

    func makeCoordinator() -> Coordinator { Coordinator(server: server, api: api, model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        if let session,
           let script = StudioWebSession.handoffScript(server: server, session: session) {
            configuration.userContentController.addUserScript(script)
            configuration.userContentController.add(
                context.coordinator, contentWorld: .defaultClient, name: StudioWebSession.handoffMessage
            )
        }

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(Theme.background)
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        model.webView = webView
        context.coordinator.observe(webView)

        // Hand the Access session the native side already holds to the web view.
        let store = configuration.websiteDataStore.httpCookieStore
        let cookies = (HTTPCookieStorage.shared.cookies ?? []).filter { $0.name.hasPrefix("CF_") }
        let group = DispatchGroup()
        for cookie in cookies {
            group.enter()
            store.setCookie(cookie) { group.leave() }
        }
        group.notify(queue: .main) {
            webView.load(URLRequest(url: startURL))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler,
        WKDownloadDelegate {
        private let server: URL
        private let api: APIClient
        private let model: StudioWebModel
        private var observations: [NSKeyValueObservation] = []
        /// Where each running download is being written.
        private var downloads: [WKDownload: URL] = [:]

        init(server: URL, api: APIClient, model: StudioWebModel) {
            self.server = server
            self.api = api
            self.model = model
        }

        /// The web app has stored its session: stop offering the pair.
        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == StudioWebSession.handoffMessage else { return }
            userContentController.removeAllUserScripts()
            api.discardPendingWebSession()
        }

        func observe(_ webView: WKWebView) {
            observations = [
                webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                    self?.model.progress = view.estimatedProgress
                },
                webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                    self?.model.isLoading = view.isLoading
                },
                webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                    self?.model.canGoBack = view.canGoBack
                },
            ]
        }

        /// WebKit lower-cases hosts; the stored address keeps what was typed.
        private func isServerHost(_ host: String?) -> Bool {
            guard let host, let own = server.host else { return false }
            return host.caseInsensitiveCompare(own) == .orderedSame
        }

        /// Links that leave the server (docs, Hugging Face) open in Safari.
        /// The web app saves files by clicking `<a download>` links, mostly to
        /// `blob:` URLs, so the download check comes before the scheme check:
        /// allowed as a navigation, the file would replace the app's page.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            if navigationAction.shouldPerformDownload { return .download }
            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
                return .allow
            }
            let internalHost = isServerHost(url.host) || CloudflareAccess.isAccessHost(url.host)
            if navigationAction.navigationType == .linkActivated, !internalHost {
                await UIApplication.shared.open(url)
                return .cancel
            }
            return .allow
        }

        /// A response the server marks as an attachment, or one the page
        /// cannot show, is saved as a file instead of being navigated to.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            let disposition = (navigationResponse.response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Disposition") ?? ""
            let isAttachment = disposition.lowercased().hasPrefix("attachment")
            return isAttachment || !navigationResponse.canShowMIMEType ? .download : .allow
        }

        func webView(
            _ webView: WKWebView,
            navigationAction: WKNavigationAction,
            didBecome download: WKDownload
        ) {
            download.delegate = self
        }

        func webView(
            _ webView: WKWebView,
            navigationResponse: WKNavigationResponse,
            didBecome download: WKDownload
        ) {
            download.delegate = self
        }

        // MARK: Downloads

        /// Files land in a folder of their own under the temporary directory;
        /// the share sheet then lets the person pick where they go.
        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String
        ) async -> URL? {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            guard (try? FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true
            )) != nil else { return nil }
            let name = (suggestedFilename as NSString).lastPathComponent
            let file = folder.appendingPathComponent(name.isEmpty ? "download" : name)
            downloads[download] = file
            return file
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let file = downloads.removeValue(forKey: download) else { return }
            guard let webView = download.webView,
                  let presenter = webView.window?.rootViewController?.topPresented else {
                Self.discard(file)
                return
            }
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.completionWithItemsHandler = { _, _, _, _ in Self.discard(file) }
            // iPad shows the sheet as a popover, which needs an anchor.
            sheet.popoverPresentationController?.sourceView = webView
            sheet.popoverPresentationController?.sourceRect = CGRect(
                x: webView.bounds.midX, y: webView.bounds.midY, width: 0, height: 0
            )
            sheet.popoverPresentationController?.permittedArrowDirections = []
            presenter.present(sheet, animated: true)
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            if let file = downloads.removeValue(forKey: download) { Self.discard(file) }
        }

        private static func discard(_ file: URL) {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }

        /// `target="_blank"` links: keep in-app pages in this view.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard let url = navigationAction.request.url else { return nil }
            if isServerHost(url.host) {
                webView.load(navigationAction.request)
            } else {
                UIApplication.shared.open(url)
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo
        ) async {
            await present(on: webView, message: message, cancellable: false)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo
        ) async -> Bool {
            await present(on: webView, message: message, cancellable: true)
        }

        @MainActor
        @discardableResult
        private func present(on webView: WKWebView, message: String, cancellable: Bool) async -> Bool {
            await withCheckedContinuation { continuation in
                guard let presenter = webView.window?.rootViewController?.topPresented else {
                    continuation.resume(returning: !cancellable)
                    return
                }
                let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
                if cancellable {
                    alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                        continuation.resume(returning: false)
                    })
                }
                alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                    continuation.resume(returning: true)
                })
                presenter.present(alert, animated: true)
            }
        }
    }
}

private extension UIViewController {
    var topPresented: UIViewController {
        var top = self
        while let next = top.presentedViewController { top = next }
        return top
    }
}
