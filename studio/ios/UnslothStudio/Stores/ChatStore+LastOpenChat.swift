// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The chat left open last, by server and account; an empty id is a new
/// chat started on purpose, which is not replaced by an older chat.
enum LastOpenChats {
    private static let defaultsKey = "chat.lastOpen"

    static func id(in scope: String) -> String? {
        saved[scope]
    }

    static func set(_ id: String, in scope: String) {
        var all = saved
        guard all[scope] != id else { return }
        all[scope] = id
        UserDefaults.standard.set(all, forKey: defaultsKey)
    }

    private static var saved: [String: String] {
        UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }
}

/// Coming back to the chat that was open when iOS ended the app or the
/// session expired. Kept under the same server-and-account scope as the
/// temporary chats, which are never kept.
extension ChatStore {
    func rememberOpenChat() {
        guard let currentThreadID, !temporaryThreadIDs.contains(currentThreadID),
              let temporaryScope else { return }
        LastOpenChats.set(currentThreadID, in: temporaryScope)
    }

    func rememberNewChat() {
        guard let temporaryScope else { return }
        LastOpenChats.set("", in: temporaryScope)
    }

    /// Opens the remembered chat when nothing else is open yet and it is
    /// still listed; otherwise the new chat stays.
    func reopenLastChat() {
        guard currentThreadID == nil, startingTemporaryChat == nil, pendingOpenThreadID == nil,
              messages.isEmpty, let temporaryScope,
              let id = LastOpenChats.id(in: temporaryScope), !id.isEmpty,
              let thread = listedThreads.first(where: { $0.id == id }) else { return }
        open(thread)
    }
}
