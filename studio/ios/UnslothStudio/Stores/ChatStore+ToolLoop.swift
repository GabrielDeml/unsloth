// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The web app's tool-loop settings (its chat settings' Tools group), kept
/// with the account's chat settings as the web app keeps them, so both apps
/// show and send the same values. Requests read them at send time
/// (`toolRequestFields`).
extension ChatStore {
    /// What the web app uses where the account has saved none.
    static let defaultMaxToolCalls = 50
    /// Minutes.
    static let defaultToolCallTimeout = 10
    /// The web app's "Max" for both limits.
    static let unlimitedToolLoop = 9999

    /// Whether the account's chat settings have been read, so the values
    /// shown are the account's and not stand-ins.
    var hasReadToolLoopSettings: Bool { accountChatDefaults.settings != .null }

    /// Whether the open chat's requests run Unsloth's tool loop at all: a
    /// cloud model runs it only when its provider takes Unsloth's tools.
    var runsStudioToolLoop: Bool { cloudModel?.supportsStudioTools ?? true }

    /// MCP lifts the cap on tool calls for the open chat, as the web app
    /// does while MCP is on.
    var toolCallCapLiftedHere: Bool { isToolOnHere(.mcp) && canUseMCP }

    /// Shows `value` at once and saves it with the account; a refused one
    /// goes back.
    func saveToolLoopSetting<Value: Equatable>(
        _ field: WritableKeyPath<AccountChatDefaults, Value?>, _ value: Value, as key: String
    ) async throws {
        let old = accountChatDefaults[keyPath: field]
        guard old != value else { return }
        let session = self.session
        accountChatDefaults[keyPath: field] = value
        let json: JSONValue
        do {
            json = try await api.send("PUT", "/api/chat/settings", body: [key: value], timeout: 20)
        } catch {
            if session == self.session { accountChatDefaults[keyPath: field] = old }
            throw error
        }
        // A read of the settings that crossed this save may have put the old value back.
        guard session == self.session else { return }
        accountChatDefaults[keyPath: field] = AccountChatDefaults(json: json["settings"])[keyPath: field]
    }
}
