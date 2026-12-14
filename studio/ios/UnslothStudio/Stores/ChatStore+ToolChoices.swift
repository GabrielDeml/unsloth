// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The account's tool choices the Tools menu changes beyond a chat's own
/// switches: which MCP servers and skills are on, and whether web search
/// brings back pictures. Written as the web app writes them, so both apps
/// show the same.
extension ChatStore {
    // MARK: MCP servers

    /// Switches an MCP server on or off for the account, as the web app's
    /// MCP menu does: a preset the account has not added yet is added
    /// switched on, and switching a server on turns MCP on for the open chat.
    func setMCPServer(_ server: MCPServer?, preset: MCPPreset? = nil, on: Bool) async throws {
        let session = self.session
        let json: JSONValue
        do {
            if let server {
                guard server.isEnabled != on else { return }
                json = try await api.send(
                    "PUT", "/api/mcp/servers/\(Self.pathComponent(server.id))", body: ["is_enabled": on], timeout: 20
                )
            } else if let preset, on {
                let body: [String: Any] = [
                    "display_name": preset.name,
                    "url": preset.url,
                    "headers": NSNull(),
                    "is_enabled": true,
                    "use_oauth": false,
                    "oauth_client_id": NSNull(),
                    "oauth_client_secret": NSNull(),
                    "oauth_callback_host": NSNull(),
                    "image_input_mappings": [Any](),
                ]
                json = try await api.send("POST", "/api/mcp/servers/", body: body, timeout: 20)
            } else {
                return
            }
        } catch {
            // A server removed or changed in the web app then shows as it is now.
            if session == self.session { await refreshMCPServers() }
            throw error
        }
        guard session == self.session, let saved = MCPServer(json: json) else { return }
        var servers = tools.mcpServers ?? []
        if let index = servers.firstIndex(where: { $0.id == saved.id }) {
            servers[index] = saved
        } else {
            servers.append(saved)
        }
        tools.mcpServers = servers
        if on { setTool(.mcp, on: true) }
    }

    /// The Decisions MCP server's address while the server has Decisions
    /// switched on (`GET /api/settings/systemone`), else `nil`, also on a
    /// server without Decisions.
    func decisionsMCPURL() async -> String? {
        guard let json = try? await api.send("GET", "/api/settings/systemone", timeout: 20),
              json["enabled"].bool == true else { return nil }
        return json["mcp_url"].string
    }

    // MARK: Skills

    /// Switches a skill on or off for the account, as the web app's Skills
    /// menu does. Switching one on turns Skills on here.
    func setSkill(_ name: String, enabled: Bool) async throws {
        // Pinned first, or switching off the last skill would read as Skills off.
        if tools.skillsSwitch == nil { tools.skillsSwitch = tools.skillsOn }
        let session = self.session
        let json: JSONValue
        do {
            json = try await api.send(
                "PUT", "/api/skills/\(Self.pathComponent(name))/enabled", body: ["enabled": enabled], timeout: 20
            )
        } catch {
            // A skill removed in the web app then leaves the list.
            if session == self.session { await refreshSkills() }
            throw error
        }
        guard session == self.session else { return }
        let saved = json["enabled"].bool ?? enabled
        if let index = tools.skills.firstIndex(where: { $0.name == name }) { tools.skills[index].enabled = saved }
        if saved { tools.skillsSwitch = true }
    }

    // MARK: Images from web search

    /// The web app's "Images from web search", saved with the account's
    /// chat settings: the server's web search returns pictures only with it
    /// on. Shown at once; a refused change is put back.
    func setSearchImages(_ on: Bool) async {
        guard accountChatDefaults.searchImages != on else { return }
        let session = self.session
        accountChatDefaults.searchImages = on
        do {
            try await api.send("PUT", "/api/chat/settings", body: ["searchImages": on], timeout: 20)
        } catch {
            guard session == self.session else { return }
            accountChatDefaults.searchImages = !on
            report(error, prefix: "Couldn't change Images from web search. ")
        }
    }
}
