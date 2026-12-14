// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Whether the account's saved memory is used in one chat, the switch the
/// web app has in a chat's context panel. What is remembered, and memory for
/// the whole account, are managed in Full Studio.
extension ChatStore {
    /// `nil` while the account has memory off, or on a server without it.
    func chatMemory(_ threadID: String) async -> Bool? {
        let json = try? await api.send(
            "GET", "/api/settings/learned-memory",
            query: [URLQueryItem(name: "thread_id", value: threadID)], timeout: 20
        )
        return json.flatMap(Self.chatMemory(in:))
    }

    /// Returns the chat's switch as the server has it afterwards.
    func setChatMemory(_ threadID: String, on: Bool) async -> Bool? {
        do {
            let json = try await api.send(
                "PUT", "/api/settings/learned-memory",
                query: [URLQueryItem(name: "thread_id", value: threadID)],
                body: ["thread_enabled": on], timeout: 20
            )
            return Self.chatMemory(in: json)
        } catch {
            report(error, prefix: "Couldn't change memory. ")
            // Offline, the read fails too: the switch goes back rather than
            // vanishing until another chat is opened.
            return await chatMemory(threadID) ?? !on
        }
    }

    nonisolated static func chatMemory(in json: JSONValue) -> Bool? {
        guard json["enabled"].bool == true else { return nil }
        return json["thread_enabled"].bool
    }
}
