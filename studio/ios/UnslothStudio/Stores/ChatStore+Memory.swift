// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Whether the account's saved memory is used in one chat, the switch the
/// web app has in a chat's context panel, and Settings › Memory: the
/// account's switch and its personal memories.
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

    /// False on a server without learned memory, or when it can't be read.
    func hasLearnedMemory() async -> Bool {
        let json = try? await api.send("GET", "/api/settings/learned-memory", timeout: 20)
        return json?["enabled"].bool != nil
    }

    /// Read as raw bytes, to keep the memories in the server's order.
    func learnedMemory() async throws -> LearnedMemory {
        let data = try await api.data("/api/settings/learned-memory", timeout: 20)
        guard let memory = LearnedMemory(data: data) else { throw APIError.invalidResponse }
        return memory
    }

    /// Sends `patch` (`enabled`, `clear`, or `key` with a null `value` to
    /// forget it) against the revision `memory` was read at.
    func updateLearnedMemory(_ memory: LearnedMemory, _ patch: [String: Any]) async throws -> LearnedMemory {
        var body = patch
        body["revision"] = memory.revision
        let json = try await api.send("PUT", "/api/settings/learned-memory", body: body, timeout: 20)
        guard let updated = LearnedMemory(json: json, order: memory.entries.map(\.key)) else {
            throw APIError.invalidResponse
        }
        if updated.enabled != memory.enabled { accountMemoryChanges += 1 }
        return updated
    }

    nonisolated static func chatMemory(in json: JSONValue) -> Bool? {
        guard json["enabled"].bool == true else { return nil }
        return json["thread_enabled"].bool
    }
}
