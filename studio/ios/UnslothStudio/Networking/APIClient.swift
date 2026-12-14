// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

enum APIError: Error, LocalizedError, Equatable {
    /// The tunnel's Cloudflare Access wants an interactive sign-in.
    case cloudflareAccessRequired
    /// The Studio session is gone (refresh token expired or revoked).
    case sessionExpired
    case passwordChangeRequired
    case server(status: Int, message: String)
    case transport(String)
    case invalidResponse
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .cloudflareAccessRequired:
            return "Your Cloudflare Access session expired. Sign in to the tunnel again."
        case .sessionExpired:
            return "Your session expired. Sign in again."
        case .passwordChangeRequired:
            return "This account must set a new password before it can be used."
        case .server(let status, let message):
            return message.isEmpty ? "The server returned an error (\(status))." : message
        case .transport(let message):
            return message
        case .invalidResponse:
            return "The server sent a response this app could not read. Check the server address."
        case .notConfigured:
            return "No server is configured."
        }
    }
}

struct ServerConfig: Equatable {
    var baseURL: URL
    /// Optional Cloudflare Access service token, sent on every request.
    var accessClientID: String?
    var accessClientSecret: String?

    var hasServiceToken: Bool {
        !(accessClientID ?? "").isEmpty && !(accessClientSecret ?? "").isEmpty
    }
}

extension URL {
    /// `scheme://host[:port]`, lower-cased and without a default port: the
    /// identity of a server however its address was typed.
    var canonicalOrigin: String {
        let scheme = (self.scheme ?? "https").lowercased()
        var origin = "\(scheme)://\((host ?? "").lowercased())"
        if let port = port, port != (scheme == "https" ? 443 : 80) { origin += ":\(port)" }
        return origin
    }
}

/// HTTP client for the Studio backend: bearer auth with single-flight token
/// refresh, Cloudflare Access detection, and SSE streaming.
actor APIClient {
    private enum Keys {
        static let access = "session.access_token"
        static let refresh = "session.refresh_token"
        static let origin = "session.origin"
        static let webAccess = "web.access_token"
        static let webRefresh = "web.refresh_token"
        static let webAccount = "web.account_id"
    }

    /// The session parked for the embedded web app until it is handed over.
    struct WebSession {
        let access: String
        let refresh: String
        /// The account's immutable id from the login response, when the server sends one.
        let accountID: String?
    }

    private var config: ServerConfig?
    private var accessToken: String?
    private var refreshToken: String?
    private var refreshTask: Task<Void, Error>?
    /// Sign-ins and password changes waiting for the server's answer. Each
    /// brings a new pair and revokes the refresh token in hand, so a refresh
    /// refused meanwhile does not mean the session is over.
    private var credentialChanges = 0
    private var webRenewal: Task<Void, Never>?
    /// Web views that carry the parked pair in their hand-off script.
    private var openWebHandoffs = 0

    private let session: URLSession
    private let redirectGuard = RedirectGuard()

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 6
        session = URLSession(configuration: configuration)
        accessToken = Keychain.get(Keys.access)
        refreshToken = Keychain.get(Keys.refresh)
    }

    // MARK: Configuration & session

    /// Points the client at a server. Stored tokens are bound to the server
    /// that issued them and dropped here when the address is another one, so
    /// they are never sent to a different host. That includes tokens a deleted
    /// install left in the Keychain.
    func configure(_ config: ServerConfig?) {
        if let config, Keychain.get(Keys.origin) != config.baseURL.canonicalOrigin {
            clearSession()
        }
        self.config = config
    }

    var hasSession: Bool { !(refreshToken ?? "").isEmpty || !(accessToken ?? "").isEmpty }

    var origin: String? { config?.baseURL.canonicalOrigin }

    /// Binds a session saved without an origin to the server address saved
    /// beside it. Builds that did not record the origin wrote such sessions;
    /// without this an update would sign the user out. Only for the address
    /// restored at launch: one typed in later proves nothing about old tokens.
    func adoptUnboundSession(for server: URL) {
        guard hasSession, Keychain.get(Keys.origin) == nil else { return }
        Keychain.set(server.canonicalOrigin, for: Keys.origin)
    }

    func clearSession() {
        storeTokens(access: nil, refresh: nil)
        discardPendingWebSession()
    }

    // MARK: Web view session

    /// Opens a second session for the embedded Studio web app, so it starts
    /// signed in. Refresh tokens are single use, so the web view cannot share
    /// the native pair. Best effort: on failure the web app asks for the
    /// password itself.
    func mintWebSession(username: String, password: String) async {
        // Only for the server the native session belongs to: the password
        // must not follow a server change made while signing in.
        guard let config, Keychain.get(Keys.origin) == config.baseURL.canonicalOrigin,
              let response = try? await send(
                  "POST", "/api/auth/login",
                  body: ["username": username, "password": password],
                  authenticated: false
              ),
              let access = response["access_token"].string,
              let refresh = response["refresh_token"].string,
              response["must_change_password"].bool != true
        else { return }
        Keychain.set(access, for: Keys.webAccess)
        Keychain.set(refresh, for: Keys.webRefresh)
        Keychain.set(response["account_id"].string, for: Keys.webAccount)
    }

    /// The pair waiting to be handed to the web view, if any.
    nonisolated func pendingWebSession() -> WebSession? {
        guard let access = Keychain.get(Keys.webAccess),
              let refresh = Keychain.get(Keys.webRefresh) else { return nil }
        return WebSession(access: access, refresh: refresh, accountID: Keychain.get(Keys.webAccount))
    }

    /// Called once the web view has stored the pair; it owns the session now.
    nonisolated func discardPendingWebSession() {
        Keychain.set(nil, for: Keys.webAccess)
        Keychain.set(nil, for: Keys.webRefresh)
        Keychain.set(nil, for: Keys.webAccount)
    }

    /// Call before building a web view. Renews the parked pair first, so a
    /// pair the server no longer accepts is never handed over, and returns
    /// it. Until the matching `endWebHandoff()` the pair is left alone: the
    /// web view's script holds this copy, and refresh tokens are single use.
    func beginWebHandoff() async -> WebSession? {
        openWebHandoffs += 1
        await renewWebSession()
        return pendingWebSession()
    }

    func endWebHandoff() {
        openWebHandoffs -= 1
    }

    /// A refresh token lasts seven days from issue and only moves on when it
    /// is used. The native pair is used all the time; the parked one is not,
    /// so it is renewed whenever the native pair is.
    private func keepWebSessionAlive() async {
        guard openWebHandoffs == 0 else { return }
        await renewWebSession()
    }

    /// Single flight, like the native refresh: the token is single use.
    private func renewWebSession() async {
        if let webRenewal {
            return await webRenewal.value
        }
        let task = Task { await self.performWebRenewal() }
        webRenewal = task
        defer { webRenewal = nil }
        await task.value
    }

    private func performWebRenewal() async {
        guard let token = Keychain.get(Keys.webRefresh) else { return }
        do {
            let response = try await send(
                "POST", "/api/auth/refresh",
                body: ["refresh_token": token],
                authenticated: false, timeout: 15
            )
            guard Keychain.get(Keys.webRefresh) == token,
                  let access = response["access_token"].string,
                  let refresh = response["refresh_token"].string else { return }
            Keychain.set(access, for: Keys.webAccess)
            Keychain.set(refresh, for: Keys.webRefresh)
        } catch APIError.server(401, _) {
            // Expired or revoked: the web app will ask for the password itself.
            if Keychain.get(Keys.webRefresh) == token { discardPendingWebSession() }
        } catch {
            // A busy or unreachable server says nothing about the pair.
        }
    }

    private func storeTokens(access: String?, refresh: String?) {
        accessToken = access
        refreshToken = refresh
        Keychain.set(access, for: Keys.access)
        Keychain.set(refresh, for: Keys.refresh)
        Keychain.set(access == nil && refresh == nil ? nil : config?.baseURL.canonicalOrigin, for: Keys.origin)
    }

    // MARK: Auth endpoints

    func health() async throws -> JSONValue {
        try await send("GET", "/api/health", authenticated: false, timeout: 20)
    }

    func authStatus() async throws -> JSONValue {
        try await send("GET", "/api/auth/status", authenticated: false, timeout: 20)
    }

    /// Returns true when the server requires a password change before use.
    func login(username: String, password: String) async throws -> Bool {
        credentialChanges += 1
        defer { credentialChanges -= 1 }
        let response = try await send(
            "POST", "/api/auth/login",
            body: ["username": username, "password": password],
            authenticated: false
        )
        return try adoptTokens(from: response)
    }

    func changePassword(current: String, new: String) async throws {
        credentialChanges += 1
        defer { credentialChanges -= 1 }
        let response = try await send(
            "POST", "/api/auth/change-password",
            body: ["current_password": current, "new_password": new]
        )
        _ = try adoptTokens(from: response)
    }

    func logout() async {
        _ = try? await send("POST", "/api/auth/logout", timeout: 10)
        clearSession()
    }

    private func adoptTokens(from response: JSONValue) throws -> Bool {
        guard let access = response["access_token"].string,
              let refresh = response["refresh_token"].string else {
            throw APIError.invalidResponse
        }
        storeTokens(access: access, refresh: refresh)
        return response["must_change_password"].bool ?? false
    }

    // MARK: Requests

    /// `body` is encoded as JSON, unless it is `Data`, which is sent as is
    /// with `contentType` (a multipart upload, say).
    @discardableResult
    func send(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        body: Any? = nil,
        contentType: String = "application/json",
        authenticated: Bool = true,
        timeout: TimeInterval = 60
    ) async throws -> JSONValue {
        let payload = try body.map { try $0 as? Data ?? JSON.encode($0) }
        var didRefresh = false

        while true {
            let sentToken = accessToken
            var request = try makeRequest(
                method, path, query: query, body: payload,
                authenticated: authenticated, timeout: timeout
            )
            if payload != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request, delegate: redirectGuard)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                throw APIError.transport(Self.describe(error))
            }
            try ensureCurrentServer(request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }

            if CloudflareAccess.isChallenge(http) { throw APIError.cloudflareAccessRequired }
            if let message = Self.httpsRedirectMessage(http, for: request) {
                throw APIError.server(status: http.statusCode, message: message)
            }

            if http.statusCode == 401, authenticated, !didRefresh {
                didRefresh = true
                try await refreshSession(after: sentToken)
                continue
            }

            guard (200..<300).contains(http.statusCode) else {
                throw Self.error(
                    status: http.statusCode, data: data,
                    authenticated: authenticated, refreshed: didRefresh
                )
            }
            if data.isEmpty || http.statusCode == 204 { return .null }
            guard let json = try? JSONValue(data: data) else {
                // A 200 HTML page instead of JSON: some proxy answered for Studio.
                if Self.looksLikeAccessPage(data) { throw APIError.cloudflareAccessRequired }
                throw APIError.invalidResponse
            }
            return json
        }
    }

    /// Downloads a file the server serves behind the session (an image a
    /// tool wrote, say) and returns its bytes.
    func data(_ path: String, query: [URLQueryItem] = [], timeout: TimeInterval = 60) async throws -> Data {
        try await download(path, query: query, timeout: timeout).data
    }

    /// `data(_:)` with the content type the server gave the bytes.
    func download(
        _ path: String, query: [URLQueryItem] = [], timeout: TimeInterval = 60
    ) async throws -> (data: Data, contentType: String?) {
        var didRefresh = false
        while true {
            let sentToken = accessToken
            var request = try makeRequest("GET", path, query: query, body: nil, authenticated: true, timeout: timeout)
            request.setValue("*/*", forHTTPHeaderField: "Accept")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request, delegate: redirectGuard)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                throw APIError.transport(Self.describe(error))
            }
            try ensureCurrentServer(request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            if CloudflareAccess.isChallenge(http) { throw APIError.cloudflareAccessRequired }
            if http.statusCode == 401, !didRefresh {
                didRefresh = true
                try await refreshSession(after: sentToken)
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw Self.error(status: http.statusCode, data: data, authenticated: true, refreshed: didRefresh)
            }
            return (data, http.value(forHTTPHeaderField: "Content-Type"))
        }
    }

    /// The size the server reports for a file it serves, without fetching
    /// it. Nil when the server does not say.
    func contentLength(_ path: String, query: [URLQueryItem] = []) async -> Int64? {
        guard let request = try? makeRequest("HEAD", path, query: query, body: nil, authenticated: true, timeout: 15),
              let (_, response) = try? await session.data(for: request, delegate: redirectGuard),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.expectedContentLength >= 0 else { return nil }
        return http.expectedContentLength
    }

    /// Opens a streaming POST and yields its server-sent events. `timeout` is
    /// how long the stream may stay silent before it counts as dropped.
    nonisolated func events(
        _ path: String,
        body: Any,
        headers: [String: String] = [:],
        timeout: TimeInterval = 600
    ) -> AsyncThrowingStream<ServerSentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let payload = try JSON.encode(body)
                    let bytes = try await self.openStream(path, body: payload, headers: headers, timeout: timeout)
                    var parser = SSEParser()
                    var line: [UInt8] = []
                    line.reserveCapacity(1024)
                    for try await byte in bytes {
                        if byte == 0x0A {
                            if line.last == 0x0D { line.removeLast() }
                            let text = String(decoding: line, as: UTF8.self)
                            line.removeAll(keepingCapacity: true)
                            if let event = parser.feed(line: text) {
                                continuation.yield(event)
                            }
                        } else {
                            line.append(byte)
                        }
                    }
                    if !line.isEmpty {
                        _ = parser.feed(line: String(decoding: line, as: UTF8.self))
                    }
                    if let event = parser.flush() { continuation.yield(event) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch let error as APIError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: APIError.transport(Self.describe(error)))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func openStream(
        _ path: String,
        body: Data,
        headers: [String: String],
        timeout: TimeInterval
    ) async throws -> URLSession.AsyncBytes {
        var didRefresh = false
        while true {
            let sentToken = accessToken
            var request = try makeRequest(
                "POST", path, query: [], body: body, authenticated: true, timeout: timeout
            )
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

            let (bytes, response) = try await session.bytes(for: request, delegate: redirectGuard)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            if CloudflareAccess.isChallenge(http) { throw APIError.cloudflareAccessRequired }

            if http.statusCode == 401, !didRefresh {
                didRefresh = true
                try await refreshSession(after: sentToken)
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                var data = Data()
                for try await byte in bytes {
                    data.append(byte)
                    if data.count > 64_000 { break }
                }
                throw Self.error(
                    status: http.statusCode, data: data, authenticated: true, refreshed: didRefresh
                )
            }
            return bytes
        }
    }

    private func makeRequest(
        _ method: String,
        _ path: String,
        query: [URLQueryItem],
        body: Data?,
        authenticated: Bool,
        timeout: TimeInterval
    ) throws -> URLRequest {
        guard let config else { throw APIError.notConfigured }
        var base = config.baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        guard var components = URLComponents(string: base + path) else { throw APIError.notConfigured }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError.notConfigured }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Unsloth-Timezone")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if authenticated, let accessToken, !accessToken.isEmpty {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if config.hasServiceToken {
            request.setValue(config.accessClientID, forHTTPHeaderField: "CF-Access-Client-Id")
            request.setValue(config.accessClientSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
        return request
    }

    /// A reply that arrives after the client was pointed at another server is
    /// dropped, so tokens in it are never stored as the new server's.
    private func ensureCurrentServer(_ request: URLRequest) throws {
        guard request.url?.canonicalOrigin == config?.baseURL.canonicalOrigin else {
            throw CancellationError()
        }
    }

    // MARK: Token refresh

    /// Refresh tokens are single-use, so concurrent 401s must share one refresh.
    /// A request refused with a token that has been replaced since is simply
    /// sent again with the new one.
    private func refreshSession(after sentToken: String?) async throws {
        guard accessToken == sentToken else { return }
        if let refreshTask {
            return try await refreshTask.value
        }
        let task = Task { try await self.performRefresh() }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    private func performRefresh() async throws {
        guard let token = refreshToken, !token.isEmpty else {
            clearSession()
            throw APIError.sessionExpired
        }
        let payload = try JSON.encode(["refresh_token": token])

        for attempt in 0..<3 {
            let request = try makeRequest(
                "POST", "/api/auth/refresh", query: [], body: payload,
                authenticated: false, timeout: 20
            )
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request, delegate: redirectGuard)
            } catch {
                throw APIError.transport(Self.describe(error))
            }
            try ensureCurrentServer(request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            if CloudflareAccess.isChallenge(http) { throw APIError.cloudflareAccessRequired }

            switch http.statusCode {
            case 200..<300:
                guard let json = try? JSONValue(data: data),
                      let access = json["access_token"].string,
                      let refresh = json["refresh_token"].string else {
                    throw APIError.invalidResponse
                }
                // A sign-in or password change answered meanwhile brought a
                // newer pair, which stays.
                guard refreshToken == token else { return }
                storeTokens(access: access, refresh: refresh)
                Task { await self.keepWebSessionAlive() }
                return
            case 429, 503:
                guard attempt < 2 else {
                    throw Self.error(status: http.statusCode, data: data, authenticated: false)
                }
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 1
                try await Task.sleep(for: .seconds(min(max(retryAfter, 0.25), 5)))
            case 401:
                // Only Studio's own 401 rejects the token. A 403 comes from a
                // proxy in front of it and says nothing about the session.
                // A newer pair from a sign-in or password change stays, and
                // one still on its way decides instead of this refusal.
                guard refreshToken == token else { return }
                if credentialChanges > 0 {
                    throw APIError.transport("The session changed while this was sent. Try again.")
                }
                clearSession()
                throw APIError.sessionExpired
            default:
                throw Self.error(status: http.statusCode, data: data, authenticated: false)
            }
        }
    }

    // MARK: Error mapping

    private static func error(
        status: Int, data: Data, authenticated: Bool, refreshed: Bool = false
    ) -> APIError {
        let message = message(from: data)
        if status == 401, authenticated {
            // Refused again with a token that was just renewed: the token is
            // not the problem, so the server's own reason (a wrong current
            // password, say) is the answer.
            let aboutRequest = refreshed && !message.isEmpty
                && !message.localizedCaseInsensitiveContains("token")
            return aboutRequest ? .server(status: status, message: message) : .sessionExpired
        }
        if status == 403, message.localizedCaseInsensitiveContains("password change required") {
            return .passwordChangeRequired
        }
        if looksLikeAccessPage(data) { return .cloudflareAccessRequired }
        return .server(status: status, message: message)
    }

    /// Reads FastAPI's `{"detail": ...}` and the OpenAI `{"error": {"message"}}` envelopes.
    static func message(from data: Data) -> String {
        guard let json = try? JSONValue(data: data) else {
            let text = String(decoding: data.prefix(300), as: UTF8.self)
            return text.contains("<html") || text.contains("<!DOCTYPE") ? "" : text
        }
        if let message = json["error"]["message"].string { return message }
        if let message = json["error"].string { return message }
        let detail = json["detail"]
        if let message = detail.string { return message }
        if let message = detail["message"].string { return message }
        let items = detail.array.compactMap { $0["msg"].string }
        if !items.isEmpty { return items.joined(separator: "\n") }
        if let message = json["message"].string { return message }
        return ""
    }

    /// The redirect guard does not follow a plain-HTTP address to its HTTPS
    /// twin: that would send request bodies in clear text first and turn a
    /// POST into a GET. Name the address to use instead.
    private static func httpsRedirectMessage(_ response: HTTPURLResponse, for request: URLRequest) -> String? {
        guard (300..<400).contains(response.statusCode),
              let source = request.url, source.scheme?.lowercased() == "http",
              let location = response.value(forHTTPHeaderField: "Location"),
              let target = URL(string: location, relativeTo: source)?.absoluteURL,
              target.scheme?.lowercased() == "https",
              target.host?.lowercased() == source.host?.lowercased() else { return nil }
        return "This server redirects to HTTPS. Use \(target.canonicalOrigin) as the address."
    }

    private static func looksLikeAccessPage(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(4000), as: UTF8.self)
        return head.contains("cloudflareaccess.com") || head.contains("Cloudflare Access")
    }

    private static func describe(_ error: Error) -> String {
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .cannotFindHost, .dnsLookupFailed:
            return "Can't find that server. Check the address and that this device can reach it."
        case .cannotConnectToHost:
            return "Can't connect to the server. Is Unsloth Studio running and reachable from this device?"
        case .notConnectedToInternet:
            return "This device is offline."
        case .timedOut:
            return "The server took too long to respond."
        case .networkConnectionLost:
            return "The connection to the server was lost."
        case .appTransportSecurityRequiresSecureConnection:
            return "That address needs HTTPS."
        case .serverCertificateUntrusted, .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot:
            return "Couldn't make a secure connection to the server."
        default:
            return urlError.localizedDescription
        }
    }
}
