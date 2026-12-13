// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Unsent composer text, one draft per chat plus one for a new chat. Kept on
/// this device only (the web app keeps its drafts in the browser too), so a
/// draft survives switching chats and the app being closed.
@MainActor
final class ChatDrafts {
    private struct Entry: Codable {
        var text: String
        var savedAt: Date
    }

    private static let defaultsKey = "chat.drafts"
    private static let newChatKey = "__new__"
    private static let maxDrafts = 40
    private static let maxCharacters = 50_000

    private var entries: [String: Entry]
    private var saveTask: Task<Void, Never>?

    init() {
        let data = UserDefaults.standard.data(forKey: Self.defaultsKey)
        entries = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    /// `nil` is the new-chat draft.
    func text(for threadID: String?) -> String {
        entries[Self.key(threadID)]?.text ?? ""
    }

    func set(_ text: String, for threadID: String?) {
        let key = Self.key(threadID)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard entries.removeValue(forKey: key) != nil else { return }
        } else {
            guard entries[key]?.text != text else { return }
            entries[key] = Entry(text: String(text.prefix(Self.maxCharacters)), savedAt: Date())
            if entries.count > Self.maxDrafts,
               let oldest = entries.min(by: { $0.value.savedAt < $1.value.savedAt })?.key {
                entries.removeValue(forKey: oldest)
            }
        }
        scheduleSave()
    }

    func remove(for threadID: String?) {
        guard entries.removeValue(forKey: Self.key(threadID)) != nil else { return }
        scheduleSave()
    }

    /// Drops every draft: on sign-out or when the app moves to another server.
    func clear() {
        entries = [:]
        saveTask?.cancel()
        saveTask = nil
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    /// Writes pending changes now, for when the app leaves the foreground.
    func flush() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        save()
    }

    /// Typing changes a draft on every keystroke; it is written once the
    /// typing pauses.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private func save() {
        saveTask = nil
        if entries.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        } else if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    private static func key(_ threadID: String?) -> String {
        threadID ?? newChatKey
    }
}
