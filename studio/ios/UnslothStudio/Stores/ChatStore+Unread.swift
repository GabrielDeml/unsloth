// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation

/// Unread marks, as in the web app: a chat whose reply finished while it was
/// not the open chat gets a dot in the chat list until it is opened. The
/// marks are kept on this device (the web app keeps them in the browser),
/// across relaunches, because replies often finish while the app is away.
enum UnreadMarks {
    private static let defaultsKey = "chat.unread"

    static func restore() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [])
    }

    static func save(_ ids: Set<String>) {
        if ids.isEmpty {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } else {
            UserDefaults.standard.set(Array(ids), forKey: defaultsKey)
        }
    }
}

/// The chats seen replying at the last look, to tell which ones finished.
struct ReplyWatch {
    var replying: Set<String> = []
    /// The session they belong to; a new session starts from scratch.
    var session: UUID?
}

extension ChatStore {
    /// Whether any pane of a chat-list row has a reply nobody has read yet.
    func isUnread(_ panes: [ChatThread]) -> Bool {
        panes.contains { unreadThreadIDs.contains($0.id) }
    }

    /// "Mark as unread" and "Mark as read" from a row's menu.
    func setUnread(_ panes: [ChatThread], _ unread: Bool) {
        let ids = panes.map(\.id)
        updateUnread { if unread { $0.formUnion(ids) } else { $0.subtract(ids) } }
        Haptics.tap()
    }

    /// A sleeping chat that woke on its own is news, as in the web app.
    func markUnread(_ panes: [ChatThread]) {
        updateUnread { $0.formUnion(panes.map(\.id)) }
    }

    /// Opening a chat reads it, with the other pane of a compare chat.
    func markRead(rowOf thread: ChatThread) {
        let rowID = thread.rowID
        let ids = threads.filter { $0.rowID == rowID }.map(\.id) + [thread.id]
        updateUnread { $0.subtract(ids) }
    }

    /// Keeps only the marks of `ids`: the chats the list still has, so marks
    /// of deleted or archived chats do not linger.
    func forgetUnread(keeping ids: Set<String>) {
        updateUnread { $0.formIntersection(ids) }
    }

    /// On sign-out or a server change.
    func clearUnread() {
        updateUnread { $0.removeAll() }
    }

    /// Follows which chats are replying, here or on another device, and
    /// marks the ones that stop while another chat is open: the web app's
    /// rule. Watches again after every change.
    func watchFinishedReplies() {
        let replying = withObservationTracking {
            replyingThreadIDs
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.watchFinishedReplies() }
        }
        noteReplying(replying)
    }

    private func noteReplying(_ replying: Set<String>) {
        defer { replyWatch = ReplyWatch(replying: replying, session: session) }
        // Sign-out and server changes drop every reply at once; that is not news.
        guard replyWatch.session == session else { return }
        // Both panes of the open compare chat are on screen in the web app,
        // and here they are one row.
        let openRow = threads.first { $0.id == currentThreadID }?.rowID
        let open = Set(threads.filter { $0.rowID == openRow && openRow != nil }.map(\.id))
        let finished = replyWatch.replying.subtracting(replying).filter {
            $0 != currentThreadID && !open.contains($0) && !deletedThreadIDs.contains($0)
        }
        if !finished.isEmpty { updateUnread { $0.formUnion(finished) } }
    }

    private func updateUnread(_ change: (inout Set<String>) -> Void) {
        var ids = unreadThreadIDs
        change(&ids)
        guard ids != unreadThreadIDs else { return }
        unreadThreadIDs = ids
        UnreadMarks.save(ids)
    }
}
