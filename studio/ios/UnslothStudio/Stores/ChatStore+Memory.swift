// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Whether the account's saved memory is used in one chat, the switch the
/// web app has in a chat's context panel, and Settings › Memory: the
/// account's switch and its personal and project memories.
extension ChatStore {
    /// `nil` while the account has memory off, or on a server without it.
    func chatMemory(_ threadID: String) async -> Bool? {
        let json = try? await api.send(
            "GET", "/api/settings/learned-memory",
            query: [URLQueryItem(name: "thread_id", value: threadID)], timeout: 20
        )
        if let json { accountMemoryOn = json["enabled"].bool }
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

    /// Reads the account's switch again when the app returns, so a change
    /// made in Full Studio shows in the open chat's menu.
    func refreshAccountMemory() async {
        guard let known = accountMemoryOn, currentThreadID != nil else { return }
        do {
            let json = try await api.send("GET", "/api/settings/learned-memory", timeout: 20)
            accountMemoryOn = json["enabled"].bool
            if accountMemoryOn != known { accountMemoryChanges += 1 }
        } catch APIError.server(let status, _) where status == 404 {
            accountMemoryOn = nil
        } catch {}
    }

    /// Read as raw bytes, to keep the memories in the server's order. An
    /// empty `projectID` reads the personal memories.
    func learnedMemory(projectID: String = "") async throws -> LearnedMemory {
        let data = try await api.data("/api/settings/learned-memory", query: Self.memoryScope(projectID), timeout: 20)
        guard let memory = LearnedMemory(data: data) else { throw APIError.invalidResponse }
        accountMemoryOn = memory.enabled
        return memory
    }

    /// Sends `patch` (`enabled`, `clear`, or `key` with a `value`, null to
    /// forget it) against the revision `memory` was read at.
    func updateLearnedMemory(
        _ memory: LearnedMemory, _ patch: [String: Any], projectID: String = ""
    ) async throws -> LearnedMemory {
        var body = patch
        body["revision"] = memory.revision
        let json = try await api.send(
            "PUT", "/api/settings/learned-memory", query: Self.memoryScope(projectID), body: body, timeout: 20
        )
        guard let updated = LearnedMemory(json: json, order: memory.entries.map(\.key)) else {
            throw APIError.invalidResponse
        }
        if updated.enabled != memory.enabled { accountMemoryChanges += 1 }
        accountMemoryOn = updated.enabled
        return updated
    }

    /// The memories saved from the open chat and how many its context limit
    /// leaves out, sized as the web app's context panel sizes them. `nil` on
    /// a server without it, or with no saved chat open.
    func openChatMemoryContext() async -> ChatMemoryContext? {
        // The server adds memory only to replies it writes.
        guard let threadID = currentThreadID, !openChatIsTemporary, cloudModel?.isOnDevice != true,
              !unsyncedThreadIDs.contains(threadID) else { return nil }
        var query = [URLQueryItem(name: "thread_id", value: threadID)]
        if let cloudModel {
            // The server sizes a connection chat's memory as its requests.
            query += [
                URLQueryItem(name: "provider_type", value: cloudModel.providerType),
                URLQueryItem(name: "provider_id", value: cloudModel.providerID),
                URLQueryItem(name: "model", value: cloudModel.modelID),
            ]
        } else {
            query.append(URLQueryItem(name: "context_length", value: String(status?.contextLength ?? 4096)))
        }
        guard let json = try? await api.send("GET", "/api/chat/memory-context", query: query, timeout: 20),
              threadID == currentThreadID else { return nil }
        return ChatMemoryContext(json: json)
    }

    /// A key for a memory added by hand, made as the web app makes it.
    nonisolated static func newMemoryKey() -> String {
        "note_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(59))
    }

    private nonisolated static func memoryScope(_ projectID: String) -> [URLQueryItem] {
        projectID.isEmpty ? [] : [URLQueryItem(name: "project_id", value: projectID)]
    }

    nonisolated static func chatMemory(in json: JSONValue) -> Bool? {
        guard json["enabled"].bool == true else { return nil }
        return json["thread_enabled"].bool
    }
}
