// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The last message of the branch each chat showed, so a chat reopens on the
/// version that was open. Kept on this device only, as the web app keeps its
/// choice in the browser.
@MainActor
final class BranchHeads {
    private static let defaultsKey = "chat.branchHeads"
    private var heads: [String: String]

    init() {
        heads = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    func head(for threadID: String) -> String? {
        heads[threadID]
    }

    func set(_ messageID: String?, for threadID: String) {
        guard heads[threadID] != messageID else { return }
        heads[threadID] = messageID
        save()
    }

    func remove(for threadID: String) {
        guard heads.removeValue(forKey: threadID) != nil else { return }
        save()
    }

    /// Forgets every chat's branch: on sign-out or when the app moves to
    /// another server.
    func clear() {
        heads = [:]
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    private func save() {
        UserDefaults.standard.set(heads, forKey: Self.defaultsKey)
    }
}
