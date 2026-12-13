// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The server pauses tool calls while Global HTTPS is on without "Allow tool
/// calls"; tools then do not run at all. Only the signed-in health read says
/// so. It is read with the account's settings, when a tool is switched on
/// and as a reply with tools starts, never on a timer.
extension ChatStore {
    /// Web search or code is on for the next message and would run on the
    /// Studio server, which is when the web app warns about the pause.
    var studioToolsOn: Bool {
        (settings.webSearchEnabled && canSearchWeb) || (tools.codeEnabled && canRunCode)
    }

    /// Shown above the composer while the server holds tool calls back.
    var showsToolCallsPaused: Bool { tools.toolCallsPaused && studioToolsOn }

    func refreshToolCallsPaused() async {
        let session = self.session
        guard let json = try? await api.send("GET", "/api/health", timeout: 20),
              session == self.session, let paused = Self.toolCallsPaused(inHealth: json) else { return }
        if paused != tools.toolCallsPaused { tools.toolCallsPaused = paused }
    }

    /// `nil` for the health answer given without a session, which leaves
    /// the flag out.
    nonisolated static func toolCallsPaused(inHealth json: JSONValue) -> Bool? {
        guard json["version"].string != nil else { return nil }
        return json["tool_calls_paused"].bool == true
    }
}
