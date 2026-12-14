// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Reading an archived chat without restoring it, as the web app allows.
/// The chat stays out of the list and has no composer until it is restored.
extension ChatStore {
    /// Whether the open chat is an archived one being read. A chat restored
    /// meanwhile, here or on another device, is listed again and is not.
    var openChatIsArchived: Bool {
        guard let id = currentThreadID, archivedOpenThread?.id == id else { return false }
        return !threads.contains { $0.id == id }
    }

    func openArchived(_ thread: ChatThread) {
        if !threads.contains(where: { $0.id == thread.id }) { archivedOpenThread = thread }
        open(thread)
    }

    /// Restores the archived chat on screen, which then stays open with its composer.
    func restoreOpenArchivedChat() async {
        guard openChatIsArchived, let thread = archivedOpenThread else { return }
        guard await unarchive([thread]).contains(thread.id) else { return }
        // Listed even when the list could not be read again.
        if !threads.contains(where: { $0.id == thread.id }) {
            var restored = thread
            restored.archived = false
            threads = (threads + [restored]).sorted { $0.updatedAt > $1.updatedAt }
        }
    }
}
