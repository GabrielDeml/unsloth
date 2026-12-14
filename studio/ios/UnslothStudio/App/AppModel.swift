// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation

/// App shell state: which server, whether we are signed in, and the gates
/// (Cloudflare Access, login, forced password change) in front of the chat.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case launching
        /// The saved server did not answer at launch; it is kept and tried again.
        case unreachable
        case setup
        case login
        case changePassword
        case ready
    }

    private enum Keys {
        static let serverAddress = "server.address"
        static let accessClientID = "server.cloudflare.clientID"
        static let accessClientSecret = "server.cloudflare.clientSecret"
    }

    private(set) var phase: Phase = .launching {
        didSet {
            guard phase == .ready, oldValue != .ready else { return }
            // Signing in got past any change of the default password.
            bootstrapDeadline = nil
            // The account may not be the one greeted before.
            greetingName = nil
            greetingText = nil
            enteredChat()
        }
    }
    private(set) var isBusy = false
    var errorMessage: String?

    /// Presents the Cloudflare Access web sign-in.
    var cloudflareChallenge: URL?

    private(set) var serverURL: URL?
    private(set) var loginMode = "single"
    private(set) var defaultUsername = "unsloth"
    /// The account of the current sign-in; only kept in memory.
    private(set) var sessionUsername: String?
    private(set) var serverVersion: String?
    /// When a network-reachable server still on its default password shuts
    /// itself down; `nil` when it will not (or the server is too old to say).
    private(set) var bootstrapDeadline: Date?

    var accessClientID: String
    var accessClientSecret: String

    /// An unsloth:// link waiting for the chat, and files opened in the app
    /// waiting for the composer; both are kept until someone is signed in.
    var pendingLink: ChatLink?
    var openedFiles: [URL] = []
    /// Bumped when a link changes the draft of the chat on screen, so the
    /// composer shows it.
    var composerDraftReloads = 0
    /// Bumped when a link's model has to be chosen in the model list, which opens it.
    var modelListRequests = 0
    /// What the empty chat's greeting calls the account: the web profile's
    /// nickname or first name, if it has one.
    private(set) var greetingName: String?
    /// The greeting text set in the web app's profile, shown in place of
    /// the picked line.
    private(set) var greetingText: String?

    let api = APIClient()
    let chat: ChatStore

    private var afterCloudflare: (() async -> Void)?
    private let defaults = UserDefaults.standard

    init() {
        chat = ChatStore(api: api)
        let clientID = defaults.string(forKey: Keys.accessClientID) ?? ""
        accessClientID = clientID
        // The Keychain outlives a deleted install and UserDefaults does not:
        // a secret without its ID is a leftover, not a token to offer.
        accessClientSecret = clientID.isEmpty ? "" : Keychain.get(Keys.accessClientSecret) ?? ""
        if let saved = defaults.string(forKey: Keys.serverAddress) {
            serverURL = URL(string: saved)
        }
        chat.onFatalError = { [weak self] error in
            self?.handleFatal(error)
        }
    }

    /// Address to prefill on first launch; set `UNSLOTH_DEFAULT_SERVER_URL` in
    /// `Config/Local.xcconfig` to bake your own server into your build.
    var suggestedAddress: String {
        if let serverURL { return serverURL.absoluteString }
        let baked = Bundle.main.object(forInfoDictionaryKey: "UnslothDefaultServerURL") as? String ?? ""
        return baked.trimmingCharacters(in: .whitespaces)
    }

    var serverHost: String { serverURL?.host ?? "" }

    // MARK: Launch & connect

    func bootstrap() async {
        CloudflareAccess.restoreCookies()
        guard let serverURL else {
            phase = .setup
            return
        }
        await api.adoptUnboundSession(for: serverURL)
        await establish()
        if phase == .launching { phase = .setup }
    }

    /// Validates and saves a server address typed by the user, then connects.
    func connect(address: String, clientID: String, clientSecret: String) async {
        guard let url = Self.normalize(address) else {
            errorMessage = "Enter the address of your Unsloth Studio server, like https://studio.example.com."
            return
        }
        if let previous = serverURL, previous.canonicalOrigin != url.canonicalOrigin {
            // Another server: drop what the old one left on this device, so
            // none of it is offered to the new one. The old session is only
            // forgotten here, not signed out on the server: that would sign
            // out every other device of the account as well.
            isBusy = true
            let leaving = chat.leaveTemporaryChat()
            chat.reset()
            chat.drafts.clear()
            SavedResearchPlans.clear()
            await leaving?.value
            await api.clearSession()
            CloudflareAccess.clearCookies(for: previous)
            await StudioWebSession.clear()
        }
        accessClientID = clientID.trimmingCharacters(in: .whitespaces)
        accessClientSecret = clientSecret.trimmingCharacters(in: .whitespaces)
        defaults.set(accessClientID, forKey: Keys.accessClientID)
        Keychain.set(accessClientSecret, for: Keys.accessClientSecret)

        serverURL = url
        defaults.set(url.absoluteString, forKey: Keys.serverAddress)
        await establish()
    }

    /// Probes the server and routes to login or straight into the chat.
    func establish() async {
        guard let serverURL else {
            phase = .setup
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        await api.configure(ServerConfig(
            baseURL: serverURL,
            accessClientID: accessClientID,
            accessClientSecret: accessClientSecret
        ))

        do {
            let status = try await api.authStatus()
            guard status["initialized"].bool != nil else { throw APIError.invalidResponse }
            loginMode = status["login_mode"].string ?? "single"
            defaultUsername = status["default_username"].string ?? "unsloth"
            bootstrapDeadline = status["bootstrap_deadline_seconds"].double.map { Date(timeIntervalSinceNow: $0) }
            if let health = try? await api.health() {
                serverVersion = health["studio_version"].string ?? health["version"].string
            }

            // Whoever signs in next may be someone else, so nothing of the
            // chat the server form kept stays.
            guard await api.hasSession else {
                chat.reset()
                phase = .login
                return
            }
            do {
                try await chat.start()
                phase = .ready
            } catch APIError.sessionExpired {
                chat.reset()
                phase = .login
            } catch APIError.passwordChangeRequired {
                phase = .changePassword
            }
        } catch APIError.cloudflareAccessRequired {
            requestCloudflareSignIn { [weak self] in await self?.establish() }
            if phase == .launching || phase == .unreachable { phase = .setup }
        } catch is CancellationError {
            // The server was changed while this one was answering.
        } catch APIError.transport(let message) where phase == .launching || phase == .unreachable {
            // Offline, or the server is asleep: not a reason to ask for its address again.
            errorMessage = message
            phase = .unreachable
        } catch {
            errorMessage = Self.describe(error)
            if phase == .launching || phase == .ready || phase == .unreachable { phase = .setup }
        }
    }

    /// Tries the saved server again after it could not be reached.
    func retryConnection() async {
        guard phase == .unreachable, !isBusy else { return }
        await establish()
    }

    /// The sign-in screen is showing again without the server having been
    /// probed: after signing out, when the session ran out, or back from the
    /// background. An account may have been added or the default password
    /// changed since the status was read, which changes what the screen asks.
    func refreshSignInStatus() async {
        let server = serverURL
        guard phase == .login || phase == .changePassword,
              let status = try? await api.authStatus(), status["initialized"].bool != nil,
              phase == .login || phase == .changePassword, server == serverURL else { return }
        loginMode = status["login_mode"].string ?? "single"
        defaultUsername = status["default_username"].string ?? "unsloth"
        bootstrapDeadline = status["bootstrap_deadline_seconds"].double.map { Date(timeIntervalSinceNow: $0) }
    }

    // MARK: Auth

    func signIn(username: String, password: String) async {
        guard !password.isEmpty, !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        let name = loginMode == "multi" && !username.isEmpty ? username : defaultUsername
        do {
            let mustChange = try await api.login(username: name, password: password)
            sessionUsername = name
            if mustChange {
                phase = .changePassword
                return
            }
            await startWebSession(username: name, password: password)
            try await chat.start()
            phase = .ready
        } catch APIError.cloudflareAccessRequired {
            requestCloudflareSignIn(then: nil)
        } catch APIError.passwordChangeRequired {
            phase = .changePassword
        } catch is CancellationError {
            // The server was changed while this one was answering.
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    func changePassword(current: String, new: String) async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await api.changePassword(current: current, new: new)
            await restartWebSession(password: new)
            try await chat.start()
            phase = .ready
        } catch is CancellationError {
            // The server was changed while this one was answering.
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    /// Gives the embedded web app a session of its own for this sign-in.
    /// Whatever an earlier sign-in left in the web view is wiped first, so on
    /// a shared device nobody opens Full Studio on the previous account's data.
    func startWebSession(username: String, password: String) async {
        await StudioWebSession.clear()
        await api.mintWebSession(username: username, password: password)
    }

    func signOut() async {
        // Deleted while the session is still good.
        let leaving = chat.leaveTemporaryChat()
        chat.reset()
        chat.drafts.clear()
        SavedResearchPlans.clear()
        // The chat screen goes at once, so nothing reads the old account back
        // into the store meanwhile; signing in waits until the server knows.
        phase = .login
        isBusy = true
        defer { isBusy = false }
        await leaving?.value
        await api.logout()
        await StudioWebSession.clear()
    }

    /// Returns to the server form, keeping the address for editing. The
    /// session and the chat stay until `connect` is given a different server,
    /// so coming back to the same one does not ask for the password again,
    /// and drafts and replies still coming in are kept.
    func changeServer() async {
        // A message about the session being left says nothing about the form.
        errorMessage = nil
        phase = .setup
    }

    /// Reads the name the web app greets the account by (`addressName`). A
    /// server without personalization leaves the greeting without a name.
    func refreshGreetingName() async {
        let session = chat.session
        guard phase == .ready,
              let json = try? await api.send("GET", "/api/settings/personalization", timeout: 15),
              session == chat.session, phase == .ready else { return }
        let profile = json["profile"]
        let nickname = (profile["nickname"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let firstName = (profile["displayName"].string ?? "")
            .split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let raw = nickname.isEmpty ? firstName : nickname
        let name = raw.count > 20 ? String(raw.prefix(20)) + "…" : raw
        greetingName = name.isEmpty ? nil : name
        // As the web app's resolveGreeting: a text greeting that is shown and set to custom.
        let customGreeting = profile["showGreetingSloth"].bool != false
            && profile["greetingStyle"].string == "text" && profile["greetingIcon"].string == "custom"
        let custom = String((profile["greetingText"].string ?? "").prefix(100))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        greetingText = customGreeting && !custom.isEmpty ? custom : nil
    }

    // MARK: Gates

    private func handleFatal(_ error: APIError) {
        switch error {
        case .cloudflareAccessRequired:
            requestCloudflareSignIn { [weak self] in
                guard let self else { return }
                await self.chat.refreshOnForeground()
            }
        case .sessionExpired:
            chat.reset()
            errorMessage = error.errorDescription
            phase = .login
            // Someone else may sign in next.
            Task { await StudioWebSession.clear() }
        case .passwordChangeRequired:
            phase = .changePassword
        default:
            break
        }
    }

    private func requestCloudflareSignIn(then action: (() async -> Void)?) {
        guard let serverURL else { return }
        if !accessClientID.isEmpty, !accessClientSecret.isEmpty {
            // Interactive sign-in cannot fix a rejected service token. Say so
            // where the user is: the chat only shows its own banner.
            let message = "Cloudflare Access rejected the service token. Check the client ID and secret, "
                + "and that the Access policy allows this token."
            if phase == .ready { chat.banner = message } else { errorMessage = message }
            return
        }
        afterCloudflare = action
        cloudflareChallenge = serverURL
    }

    func cloudflareFinished(success: Bool) {
        cloudflareChallenge = nil
        let action = afterCloudflare
        afterCloudflare = nil
        guard success else {
            if phase != .ready {
                errorMessage = "Cloudflare Access sign-in was cancelled."
            }
            return
        }
        if let action { Task { await action() } }
    }

    // MARK: Helpers

    /// Accepts what people paste: bare hosts, `host:port`, or a full page URL
    /// such as `http://box:8000/chat`. Only the origin is kept.
    static func normalize(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            let hostPort = text.split(separator: "/").first.map(String.init) ?? text
            let host = hostPort.split(separator: ":").first.map(String.init) ?? hostPort
            let hasPort = hostPort.contains(":")
            let isLocal = !host.contains(".") || host.hasSuffix(".local")
                || host.allSatisfy { $0.isNumber || $0 == "." }
            text = ((isLocal || hasPort) ? "http://" : "https://") + text
        }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { return nil }
        components.scheme = scheme
        components.path = ""
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.url
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
