// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

extension ChatStore {
    /// Creates a saved prompt, or replaces `original`, the way the web app's
    /// prompt library writes one (`PUT /api/prompts/entries/{id}`).
    func savePrompt(name: String, text: String, replacing original: SavedPrompt? = nil) async throws -> SavedPrompt {
        let now = Date().milliseconds
        let id = original?.id
            ?? String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry: [String: Any] = [
            "id": id,
            "name": title.isEmpty ? "Untitled Prompt" : title,
            "text": text.trimmingCharacters(in: .whitespacesAndNewlines),
            "createdAt": original?.createdAt ?? now,
            "updatedAt": now,
        ]
        let json = try await api.send("PUT", "/api/prompts/entries/\(Self.pathComponent(id))", body: entry)
        guard let saved = SavedPrompt(json: json) else { throw APIError.invalidResponse }
        return saved
    }

    func deletePrompt(_ prompt: SavedPrompt) async throws {
        try await api.send("DELETE", "/api/prompts/entries/\(Self.pathComponent(prompt.id))")
    }
}
