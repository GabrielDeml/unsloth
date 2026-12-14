// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Account settings that Settings changes, written as the web app writes
/// them so both apps show the same values: the global system prompt (with
/// the client preferences), and the default approval mode and Deep Research
/// limits (with the chat settings). Read with the account's chat settings.
struct AccountSettings: Equatable {
    /// `nil` until read, and on a server that keeps no global prompt.
    var globalPrompt: String?
    /// "ask", "auto" or "off", as the web app saves it; `nil` until read.
    var permissionMode: String?
    /// `nil` until read.
    var research: ResearchLimits?
    /// Read each time Settings opens (see ChatStore+CustomInstructions);
    /// `nil` until then, and on a server without them.
    var chatMemory: ChatMemory?
}

/// What every Deep Research run of the account is held to.
struct ResearchLimits: Equatable {
    var allowedDomains: [String] = []
    var blockedDomains: [String] = []
    /// Seconds per model request; 0 is no limit.
    var modelTimeout = 0

    static let maxTimeout = 365 * 24 * 3600
    /// The web app's limit per list.
    static let maxDomains = 100

    init(settings: JSONValue) {
        let policy = settings["researchWebsitePolicy"]
        allowedDomains = policy["allowedDomains"].stringArray
        blockedDomains = policy["blockedDomains"].stringArray
        let timeout = settings["researchModelTimeoutSeconds"].int ?? 0
        modelTimeout = timeout == 0 || (10...Self.maxTimeout).contains(timeout) ? timeout : 0
    }

    /// The host of a typed domain or address, as the web app takes it:
    /// "https://www.arXiv.org/abs" is "www.arxiv.org". `nil` for anything
    /// else, a port included.
    static func domain(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: { $0.isWhitespace || $0 == "\\" }),
              let url = URLComponents(string: value.contains("://") ? value : "https://" + value),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.user == nil, url.password == nil, url.port == nil,
              var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty || host.count > 253 ? nil : host
    }
}

extension ChatStore {
    // MARK: Reading

    /// From the account's chat settings (`GET /api/chat/settings`).
    func adoptAccountSettings(_ settings: JSONValue) {
        accountSettings.permissionMode = Self.webPermissionMode(settings)
        accountSettings.research = ResearchLimits(settings: settings)
    }

    /// From the client preferences, whose answer leaves the global prompt
    /// out on a server that keeps none.
    func adoptGlobalPrompt(_ preferences: JSONValue) {
        let global = preferences["globalSystemPrompt"]
        settingsWrites.instructions.globalPrompt = global["systemPrompt"].string ?? ""
        settingsWrites.instructions.globalVariables = global["systemVariables"].string ?? ""
        accountSettings.globalPrompt = preferences.object?["globalSystemPrompt"] == nil
            ? nil : settingsWrites.instructions.globalPrompt
    }

    /// The account's mode as the web app reads it: the older
    /// `confirmToolCalls` where no mode is saved, and "auto" with neither.
    private static func webPermissionMode(_ settings: JSONValue) -> String {
        if let mode = settings["permissionMode"].string, ["ask", "auto", "off"].contains(mode) { return mode }
        guard let confirm = settings["confirmToolCalls"].bool else { return "auto" }
        return confirm ? "ask" : "off"
    }

    // MARK: Saving

    /// Saves the global prompt alone, as the web app sends a changed field:
    /// the server merges it, so variables edited on the web stay.
    func saveGlobalPrompt(_ text: String) async throws {
        let session = self.session
        let body: [String: Any] = ["globalSystemPrompt": ["systemPrompt": text]]
        let json = try await api.send("PUT", "/api/settings/client-preferences", body: body, timeout: 20)
        guard session == self.session else { return }
        adoptGlobalPrompt(json)
    }

    /// The mode new chats start with, saved as the web app saves it. New
    /// chats on this device follow it from then on, rather than a mode
    /// picked here before.
    func setDefaultPermissionMode(_ mode: ToolPermissionMode) async throws {
        let old = accountSettings.permissionMode
        guard old != nil, old != mode.rawValue else { return }
        let session = self.session
        accountSettings.permissionMode = mode.rawValue
        try await saveChatSettings(["permissionMode": mode.rawValue, "confirmToolCalls": true]) {
            $0.permissionMode = old
        }
        if session == self.session { tools.followAccountPermissionMode() }
    }

    /// Saves what changed in the Deep Research limits.
    func saveResearchLimits(_ limits: ResearchLimits) async throws {
        guard let old = accountSettings.research, limits != old else { return }
        var patch: [String: Any] = [:]
        if limits.allowedDomains != old.allowedDomains || limits.blockedDomains != old.blockedDomains {
            patch["researchWebsitePolicy"] = [
                "allowedDomains": limits.allowedDomains,
                "blockedDomains": limits.blockedDomains,
            ]
        }
        if limits.modelTimeout != old.modelTimeout { patch["researchModelTimeoutSeconds"] = limits.modelTimeout }
        accountSettings.research = limits
        try await saveChatSettings(patch) { $0.research = old }
    }

    /// Sends a change shown already; a refused one is put back.
    private func saveChatSettings(_ patch: [String: Any], revert: (inout AccountSettings) -> Void) async throws {
        let session = self.session
        let json: JSONValue
        do {
            json = try await api.send("PUT", "/api/chat/settings", body: patch, timeout: 20)
        } catch {
            if session == self.session { revert(&accountSettings) }
            throw error
        }
        guard session == self.session else { return }
        tools.accountPermissionMode = ToolPermissionMode(accountSettings: json["settings"])
        adoptAccountSettings(json["settings"])
    }
}
