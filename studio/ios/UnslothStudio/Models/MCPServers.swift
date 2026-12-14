// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// An MCP server saved with the account (`GET /api/mcp/servers/`). Its
/// switch is the account's, shared with the web app's MCP menu.
struct MCPServer: Equatable, Identifiable {
    let id: String
    let name: String
    let url: String
    var isEnabled: Bool
    /// Blender and the editor integrations, set up in the web app: the
    /// server lets this app only switch them off.
    let managed: Bool
    /// Why the server's tools were refused when last tried.
    let problem: String?

    init?(json: JSONValue) {
        guard let id = json["id"].string, let url = json["url"].string else { return nil }
        self.id = id
        self.url = url
        name = json["display_name"].string ?? url
        isEnabled = json["is_enabled"].bool ?? true
        managed = json["builtin_id"].string != nil
        problem = json["probe_error"].string
    }

    /// The URL as the web app compares them, so a preset finds its row:
    /// Studio's own endpoints match under any loopback host and port.
    static func comparableURL(_ url: String) -> String {
        var trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if let parts = URLComponents(string: trimmed), parts.scheme?.lowercased() == "http",
           let host = parts.host?.lowercased(), isLoopback(host) {
            var path = parts.path
            while path.hasSuffix("/") { path.removeLast() }
            if path == "/mcp/studio-tools" { return "studio:tools" }
            if path == "/mcp/decisions" { return "studio:decisions" }
        }
        return trimmed.lowercased()
    }

    private static func isLoopback(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" || host == "[::1]" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets[0] == "127"
            && octets.allSatisfy { octet in Int(octet).map { (0...255).contains($0) && String($0) == octet } ?? false }
    }
}

/// The web app's MCP menu presets, offered whether or not the account has
/// added them yet; switching one on adds it as the web app does.
struct MCPPreset: Identifiable {
    let id: String
    let name: String
    let url: String
    /// The menu's label where it differs from the saved name.
    var label: String?

    static let all = [
        MCPPreset(id: "unsloth-studio", name: "Unsloth", url: "http://127.0.0.1/mcp/studio-tools"),
        MCPPreset(id: "unsloth-docs", name: "Unsloth Docs", url: "https://unsloth.ai/docs/~gitbook/mcp"),
        MCPPreset(id: "context7", name: "Context7", url: "https://mcp.context7.com/mcp", label: "Context7 (Realtime Docs)"),
        MCPPreset(id: "huggingface", name: "Hugging Face", url: "https://huggingface.co/mcp"),
    ]

    /// Offered after the others while the server has Decisions switched on,
    /// at the address the server gives.
    static func decisions(url: String) -> MCPPreset {
        MCPPreset(id: "unsloth-decisions", name: "Unsloth Decisions", url: url)
    }

    /// The account's row for this preset, if it has one.
    func server(in servers: [MCPServer]) -> MCPServer? {
        let key = MCPServer.comparableURL(url)
        return servers.first { MCPServer.comparableURL($0.url) == key }
    }

    /// Servers the account added itself, apart from the presets, the
    /// managed integrations and Studio's Decisions server, as the web app
    /// lists them.
    static func custom(in servers: [MCPServer]) -> [MCPServer] {
        let presetKeys = Set(all.map { MCPServer.comparableURL($0.url) })
        return servers.filter { server in
            let key = MCPServer.comparableURL(server.url)
            return !server.managed && key != "studio:decisions" && key != "studio:tools" && !presetKeys.contains(key)
        }
    }
}
