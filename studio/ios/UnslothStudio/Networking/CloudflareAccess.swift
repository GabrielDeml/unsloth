// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import SwiftUI
import WebKit

/// Support for Studio servers published through a Cloudflare tunnel that is
/// protected by Cloudflare Access.
///
/// Access answers unauthenticated requests with a redirect to
/// `<team>.cloudflareaccess.com`. The app completes that sign-in once in a web
/// view, then carries the resulting `CF_Authorization` cookie on its API calls.
enum CloudflareAccess {
    static let cookieName = "CF_Authorization"
    private static let keychainKey = "cloudflare.access.cookies"

    /// True when a response is Access asking the client to sign in.
    static func isChallenge(_ response: HTTPURLResponse) -> Bool {
        if let challenge = response.value(forHTTPHeaderField: "WWW-Authenticate"),
           challenge.localizedCaseInsensitiveContains("Cloudflare-Access") {
            return true
        }
        if (300..<400).contains(response.statusCode),
           let location = response.value(forHTTPHeaderField: "Location"),
           let host = URL(string: location)?.host {
            return host.hasSuffix("cloudflareaccess.com")
        }
        // Access serves its own HTML error page for an expired/invalid session.
        if response.statusCode == 403, response.value(forHTTPHeaderField: "Cf-Access-Domain") != nil {
            return true
        }
        return false
    }

    static func isAccessHost(_ host: String?) -> Bool {
        host?.hasSuffix("cloudflareaccess.com") ?? false
    }

    // MARK: Cookie persistence

    /// Copies the Access cookies out of the web view into the shared cookie
    /// storage used by URLSession, and remembers them across launches.
    @MainActor
    static func adoptCookies(from store: WKHTTPCookieStore, for server: URL) async -> Bool {
        let cookies = await store.allCookies()
        let relevant = cookies.filter { cookie in
            guard let host = server.host else { return false }
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            return host == domain || host.hasSuffix("." + domain)
        }
        guard relevant.contains(where: { $0.name == cookieName }) else { return false }
        for cookie in relevant { HTTPCookieStorage.shared.setCookie(cookie) }
        persist(relevant.filter { $0.name.hasPrefix("CF_") })
        return true
    }

    /// Restores remembered Access cookies; call once at launch.
    static func restoreCookies() {
        guard let json = Keychain.get(keychainKey),
              let data = json.data(using: .utf8),
              let stored = try? JSONDecoder().decode([StoredCookie].self, from: data) else { return }
        for item in stored {
            if let expires = item.expires, expires < Date() { continue }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: item.name,
                .value: item.value,
                .domain: item.domain,
                .path: item.path,
            ]
            if item.secure { properties[.secure] = "TRUE" }
            if let expires = item.expires { properties[.expires] = expires }
            if let cookie = HTTPCookie(properties: properties) {
                HTTPCookieStorage.shared.setCookie(cookie)
            }
        }
    }

    static func clearCookies(for server: URL?) {
        Keychain.set(nil, for: keychainKey)
        let storage = HTTPCookieStorage.shared
        for cookie in storage.cookies ?? [] where cookie.name.hasPrefix("CF_") {
            storage.deleteCookie(cookie)
        }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            for cookie in cookies where cookie.name.hasPrefix("CF_") {
                WKWebsiteDataStore.default().httpCookieStore.delete(cookie)
            }
        }
    }

    private struct StoredCookie: Codable {
        var name: String
        var value: String
        var domain: String
        var path: String
        var secure: Bool
        var expires: Date?
    }

    private static func persist(_ cookies: [HTTPCookie]) {
        let stored = cookies.map {
            StoredCookie(
                name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                secure: $0.isSecure, expires: $0.expiresDate
            )
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        Keychain.set(String(data: data, encoding: .utf8), for: keychainKey)
    }
}

/// Lets URLSession follow a redirect only within the server's own origin. One
/// to another host surfaces as a 3xx response, so an Access login redirect is
/// seen instead of a 200 HTML page. One to another scheme or port is not
/// followed either: URLSession would re-issue a POST as a GET there, after the
/// body already went out over the original scheme.
final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let sameOrigin = request.url?.canonicalOrigin == task.originalRequest?.url?.canonicalOrigin
        completionHandler(sameOrigin ? request : nil)
    }
}

// MARK: - Sign-in sheet

/// Presents the Cloudflare Access login for `server` and reports back once the
/// tunnel hands the browser through to Studio.
struct CloudflareAccessSheet: View {
    let server: URL
    var onFinish: (Bool) -> Void

    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            AccessWebView(server: server, isLoading: $isLoading) { success in
                onFinish(success)
            }
            .ignoresSafeArea(edges: .bottom)
            .overlay(alignment: .top) {
                if isLoading {
                    ProgressView()
                        .padding(10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                }
            }
            .navigationTitle("Sign in to your tunnel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onFinish(false) }
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct AccessWebView: UIViewRepresentable {
    let server: URL
    @Binding var isLoading: Bool
    var onFinish: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        // The sign-in page is shown in a sheet: an iPad would otherwise lay
        // it out at desktop width and shrink it.
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        // Hit an API path: it is tiny, and Access protects it like any other.
        webView.load(URLRequest(url: server.appending(path: "api/health")))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: AccessWebView
        private var finished = false

        init(_ parent: AccessWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
            checkForSession(in: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            parent.isLoading = false
            // The JSON health response can be handed off as a download; the
            // cookie is already set by then.
            checkForSession(in: webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            if let url = navigationResponse.response.url,
               url.host == parent.server.host,
               !CloudflareAccess.isAccessHost(url.host) {
                // Back on the Studio host: Access let us through.
                let adopted = await CloudflareAccess.adoptCookies(
                    from: webView.configuration.websiteDataStore.httpCookieStore,
                    for: parent.server
                )
                if adopted {
                    finish(true)
                    return .cancel
                }
            }
            return .allow
        }

        private func checkForSession(in webView: WKWebView) {
            guard !finished, let host = webView.url?.host, host == parent.server.host else { return }
            Task { @MainActor in
                let adopted = await CloudflareAccess.adoptCookies(
                    from: webView.configuration.websiteDataStore.httpCookieStore,
                    for: parent.server
                )
                if adopted { finish(true) }
            }
        }

        private func finish(_ success: Bool) {
            guard !finished else { return }
            finished = true
            DispatchQueue.main.async { self.parent.onFinish(success) }
        }
    }
}
