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

/// How far the finished runs of scheduled tasks have been read: the web
/// app's record, kept on this device as the web app keeps it in the browser.
struct SeenScheduledRuns: Codable {
    /// Server time (ms) from which finished runs are still news.
    var since: Double
    /// Runs already taken at or after `since`.
    var ids: [String]

    private static let defaultsKey = "chat.scheduledRunsSeen"

    static func restore() -> SeenScheduledRuns? {
        UserDefaults.standard.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    static func save(_ seen: SeenScheduledRuns?) {
        if let data = seen.flatMap({ try? JSONEncoder().encode($0) }) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
    }
}

/// One look at finished scheduled-task runs, not yet applied.
struct FinishedScheduledRuns {
    let runs: [JSONValue]
    let cursor: SeenScheduledRuns
    let session: UUID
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
        SeenScheduledRuns.save(nil)
    }

    /// Marks the chats that scheduled tasks wrote since the last look, as
    /// the web app does when a run finishes. Read with the chat list instead
    /// of on a timer, and applied after it, so a chat the list read does not
    /// have yet keeps its mark; a server without scheduled tasks marks nothing.
    func markScheduledRunChats(_ finished: FinishedScheduledRuns?) {
        guard let finished, finished.session == session else { return }
        // Another refresh may have taken some of these meanwhile.
        let stored = SeenScheduledRuns.restore()
        let taken = Set(stored?.ids ?? [])
        let mine = finished.runs.filter { run in
            !taken.contains(run["id"].string ?? "")
                && (run["finishedAt"].double ?? .infinity) >= (stored?.since ?? -.infinity)
        }
        SeenScheduledRuns.save(SeenScheduledRuns(
            since: max(stored?.since ?? 0, finished.cursor.since),
            ids: Array(((stored?.ids ?? []) + mine.compactMap { $0["id"].string }).suffix(Self.seenRunLimit))
        ))
        let openRow = threads.first { $0.id == currentThreadID }?.rowID
        let chats = mine.compactMap { run -> String? in
            guard run["status"].string == "succeeded", let id = run["threadId"].string, !id.isEmpty else { return nil }
            return id
        }.filter { id in
            id != currentThreadID && !deletedThreadIDs.contains(id)
                && (openRow == nil || threads.first { $0.id == id }?.rowID != openRow)
        }
        if !chats.isEmpty { updateUnread { $0.formUnion(chats) } }
    }

    /// The web app's bounds: runs older than a day are not news, the cursor
    /// starts a minute back so a run saved just before the server's clock
    /// was read is not missed, and the server sends 200 runs a page.
    private static let catchUpMS: Double = 24 * 60 * 60_000
    private static let cursorSlackMS: Double = 60_000
    private static let seenRunLimit = 200
    private static let pagesPerLook = 10

    /// Runs finished since the stored record that it has not taken, and the
    /// record after them, as the web app's `collectFinishedRuns`. The first
    /// look only sets where the next one starts.
    func finishedScheduledRuns() async -> FinishedScheduledRuns? {
        let session = self.session
        var record = SeenScheduledRuns.restore()
        var fresh: [JSONValue] = []
        for page in 1...Self.pagesPerLook {
            guard var answer = await scheduledRunActivity(since: record?.since),
                  let now = answer["now"].double else { return nil }
            let oldest = now - Self.catchUpMS
            if page == 1, let seen = record, seen.since < oldest {
                record = SeenScheduledRuns(since: oldest, ids: seen.ids)
                guard let caughtUp = await scheduledRunActivity(since: oldest) else { return nil }
                answer = caughtUp
            }
            let taken = Set(record?.ids ?? [])
            let runs = answer["runs"].array
            let unseen = runs.filter { run in run["id"].string.map { !taken.contains($0) } ?? false }
            fresh += unseen
            let more = answer["more"].bool == true
            let reached = more ? runs.last?["finishedAt"].double ?? now - Self.cursorSlackMS : now - Self.cursorSlackMS
            record = SeenScheduledRuns(
                since: max(record?.since ?? 0, reached),
                ids: Array(((record?.ids ?? []) + unseen.compactMap { $0["id"].string }).suffix(Self.seenRunLimit))
            )
            if !more { break }
        }
        return record.map { FinishedScheduledRuns(runs: fresh, cursor: $0, session: session) }
    }

    private func scheduledRunActivity(since: Double?) async -> JSONValue? {
        let query = since.map { [URLQueryItem(name: "since", value: String(Int64(max(0, $0))))] } ?? []
        return try? await api.send("GET", "/api/scheduled-tasks/runs", query: query, timeout: 15)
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
