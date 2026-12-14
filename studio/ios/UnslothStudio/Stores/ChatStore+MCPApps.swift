// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The two server endpoints an MCP App view reaches through its host, as
/// the web app calls them: reading a `ui://` resource of the view's own
/// server, and running one of that server's tools for the view.
extension ChatStore {
    /// `{uri, mime_type, text, blob, ui, contents}`.
    func mcpAppResource(serverID: String, uri: String, threadID: String) async throws -> JSONValue {
        try await api.send(
            "GET", "/api/mcp/servers/\(Self.pathComponent(serverID))/ui-resource",
            query: [
                URLQueryItem(name: "uri", value: uri),
                URLQueryItem(name: "thread_id", value: threadID),
                URLQueryItem(name: "session_id", value: sandboxSessionID(for: threadID)),
            ],
            timeout: 90
        )
    }

    /// `{content, structured_content, is_error, meta}`. A call the chat's
    /// mode asks about is refused with a 409 unless it is sent as approved,
    /// which is only after the reader allowed that call.
    func callMCPAppTool(
        serverID: String, name: String, arguments: [String: JSONValue], approved: Bool, threadID: String
    ) async throws -> JSONValue {
        try await api.send(
            "POST", "/api/mcp/servers/\(Self.pathComponent(serverID))/ui-tool-call",
            body: [
                "tool_name": name,
                "arguments": JSONValue.object(arguments).any,
                "thread_id": threadID,
                "session_id": sandboxSessionID(for: threadID),
                "permission_mode": permissionMode(threadID: threadID).rawValue,
                "approved": approved,
            ],
            timeout: 90
        )
    }
}
