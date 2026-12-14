// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The account's custom instructions: Studio's own AGENTS.md, which every
/// chat reads while it is switched on (`/api/settings/chat-memory`, the web
/// app's Settings › Custom instructions).
struct ChatMemory: Equatable {
    var enabled: Bool
    var text: String
    /// Where the server keeps the file, as it names it.
    var path: String
    var maxBytes: Int
    /// The server's environment keeps AGENTS.md out of chats, whatever the switch says.
    var lockedByEnvironment: Bool

    init?(json: JSONValue) {
        guard let enabled = json["enabled"].bool, let text = json["text"].string else { return nil }
        self.enabled = enabled
        self.text = text
        path = json["path"].string ?? ""
        maxBytes = json["max_bytes"].int ?? 32 * 1024
        lockedByEnvironment = json["locked_by_environment"].bool ?? false
    }

    /// The text as the server saves it, so equal notes compare equal.
    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The saved file's size in bytes, which the server holds to `maxBytes`.
    static func bytes(_ text: String) -> Int {
        let body = normalized(text)
        return body.isEmpty ? 0 : body.utf8.count + 1
    }
}

extension ChatStore {
    /// Reads the custom instructions afresh, so Settings never shows an
    /// older copy. A server without them, or a failed read, shows none.
    func refreshChatMemory() async {
        let session = self.session
        accountSettings.chatMemory = nil
        let json = try? await api.send("GET", "/api/settings/chat-memory", timeout: 20)
        guard session == self.session else { return }
        accountSettings.chatMemory = json.flatMap(ChatMemory.init(json:))
    }

    /// Saves `text` over the instructions it was edited from (`base`). When
    /// they changed on the server meanwhile, from the web app or another
    /// device, nothing is saved: the newer ones are kept to show, and this
    /// returns false.
    func saveChatMemoryText(_ text: String, editedFrom base: String) async throws -> Bool {
        let session = self.session
        let current = try await api.send("GET", "/api/settings/chat-memory", timeout: 20)
        guard session == self.session else { throw CancellationError() }
        // A newer copy that already says what was typed is no conflict.
        if let latest = ChatMemory(json: current), ChatMemory.normalized(latest.text) != ChatMemory.normalized(base),
           ChatMemory.normalized(latest.text) != ChatMemory.normalized(text) {
            accountSettings.chatMemory = latest
            return false
        }
        let json = try await api.send("PUT", "/api/settings/chat-memory", body: ["text": text], timeout: 20)
        guard session == self.session else { throw CancellationError() }
        adoptSavedChatMemory(json)
        return true
    }

    /// Switches the instructions on or off for every chat, shown at once; a
    /// refused change goes back.
    func setChatMemoryEnabled(_ enabled: Bool) async throws {
        guard let old = accountSettings.chatMemory?.enabled, old != enabled else { return }
        let session = self.session
        accountSettings.chatMemory?.enabled = enabled
        let json: JSONValue
        do {
            json = try await api.send("PUT", "/api/settings/chat-memory", body: ["enabled": enabled], timeout: 20)
        } catch {
            if session == self.session { accountSettings.chatMemory?.enabled = old }
            throw error
        }
        guard session == self.session else { return }
        adoptSavedChatMemory(json)
    }

    /// Takes the server's answer, and reads AGENTS.md again so the next
    /// message sends what was saved.
    private func adoptSavedChatMemory(_ json: JSONValue) {
        if let saved = ChatMemory(json: json) { accountSettings.chatMemory = saved }
        Task { await refreshAgentsMd(project: nil) }
    }
}
