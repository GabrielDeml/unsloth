// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation

/// Waking sleeping chats that come back on their own: one timer for the
/// nearest wake time, and the rows whose wake is already on its way.
struct SleepWatch {
    /// Rows being woken, or whose reply the server is being asked about,
    /// so each wake is written once.
    var waking: Set<String> = []
    /// Automatic wakes that failed in a row, per row, so each retry waits longer.
    var failures: [String: Int] = [:]
    var timer: Task<Void, Never>?
    var timerDue: Date?
}

extension ChatThread {
    /// Asleep in the same way as `other`, to the millisecond the server keeps.
    func sleepsSameWay(as other: ChatThread) -> Bool {
        sleepsUntilRunEnds == other.sleepsUntilRunEnds && sleepUntil?.milliseconds == other.sleepUntil?.milliseconds
    }
}

extension SidebarRow {
    /// Asleep until its reply ends: any pane, as the server groups a compare.
    var sleepsUntilRunEnds: Bool { panes.contains { $0.sleepsUntilRunEnds } }

    /// A sleep whose time has passed but that no device has cleared yet.
    func sleepIsOver(at now: Date) -> Bool {
        guard !sleepsUntilRunEnds, let until = panes.compactMap(\.sleepUntil).max() else { return false }
        return until <= now
    }

    /// When the row comes back, for the Sleeping list.
    var wakesAt: Date? { sleepsUntilRunEnds ? nil : panes.compactMap(\.sleepUntil).max() }
}

/// Sleeping chats, as in the web app: a chat put to sleep leaves the list
/// until a time or until its reply ends, then comes back marked unread.
/// Every pane of a compare chat sleeps and wakes together.
extension ChatStore {
    private static let recheckDelay: Duration = .seconds(5)
    /// The longest wait between retries of a wake that keeps failing.
    private static let longestRetrySeconds = 300

    /// The thread list carries `sleepUntil` (null when awake) only on a server
    /// that can put chats to sleep; on an older one Sleep is not offered.
    func noteSleepSupport(in listed: [JSONValue]) {
        guard let first = listed.first?.object else { return }
        let supported = first.keys.contains("sleepUntil")
        if supported != canSleepChats { canSleepChats = supported }
    }

    /// The server can only write a chat it has.
    func canSleep(_ row: SidebarRow) -> Bool {
        canSleepChats && !row.panes.contains { unsyncedThreadIDs.contains($0.id) }
    }

    func resetSleep() {
        sleepWatch.timer?.cancel()
        sleepWatch = SleepWatch()
        canSleepChats = false
    }

    // MARK: Asked for

    /// Puts a row to sleep. It leaves the list at once; the open chat makes
    /// way for a new one, in the same project, once the server has it.
    func sleep(_ row: SidebarRow, _ target: SleepTarget) {
        guard canSleep(row) else { return }
        let ids = Set(row.panes.map(\.id))
        let previous = threads.filter { ids.contains($0.id) }
        switch target {
        case .until(let date): setSleep(of: ids, until: date, runEnd: false)
        case .replyEnds: setSleep(of: ids, until: nil, runEnd: true)
        }
        Haptics.tap()
        let session = self.session
        Task {
            do {
                try await patchSleep(of: row.panes, body: target.patch)
                guard session == self.session else { return }
                if let open = currentThread, ids.contains(open.id) {
                    if let projectID = project(id: open.projectID)?.id {
                        newChat(inProject: projectID)
                    } else {
                        newChat()
                    }
                }
                // Says where the chat went: it waits folded at the bottom of the list.
                let confirmation = target.confirmation(now: Date())
                noticeText = confirmation
                banner = confirmation
            } catch {
                guard session == self.session else { return }
                restore(previous)
                report(error, prefix: "Couldn't put the chat to sleep. ")
            }
        }
    }

    /// "Wake" in the Sleeping list: the chat returns to its place by its own
    /// last activity, as in the web app.
    func wake(_ row: SidebarRow) {
        let ids = Set(row.panes.map(\.id))
        let previous = threads.filter { ids.contains($0.id) }
        setSleep(of: ids, until: nil, runEnd: false)
        Haptics.tap()
        let session = self.session
        Task {
            do {
                try await patchSleep(of: row.panes, body: ["sleepUntil": NSNull(), "sleepEvent": NSNull()])
            } catch {
                guard session == self.session else { return }
                restore(previous)
                report(error, prefix: "Couldn't wake the chat. ")
            }
        }
    }

    /// A new message wakes a sleeping chat on the server (it clears the
    /// sleep as it stores the message); the list follows without a write.
    func forgetSleep(rowOf thread: ChatThread) {
        let ids = Set(threads.filter { $0.rowID == thread.rowID }.map(\.id) + [thread.id])
        guard threads.contains(where: { ids.contains($0.id) && ($0.sleepUntil != nil || $0.sleepsUntilRunEnds) }) else { return }
        setSleep(of: ids, until: nil, runEnd: false)
    }

    // MARK: Coming back on their own

    /// Watches the list and the replies in progress, and wakes the chats
    /// whose time has passed or whose reply has ended. Watches again after
    /// every change.
    func watchSleepingChats() {
        let (threads, replying) = withObservationTracking {
            (self.threads, followedReplyThreadIDs)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.watchSleepingChats() }
        }
        wakeDueChats(SidebarRow.rows(from: threads), replying: replying)
    }

    /// Replies this device follows. The server's list of replies elsewhere
    /// is only refreshed now and then, so for those the server is asked.
    private var followedReplyThreadIDs: Set<String> {
        Set(replies.values.map(\.threadID)).union(researchingThreadIDs)
    }

    /// The web app's rule: a chat whose time has passed comes back at once;
    /// one waiting for its reply comes back once nothing runs in it, which
    /// the server confirms, since a reply may run on another device.
    private func wakeDueChats(_ rows: [SidebarRow], replying: Set<String>) {
        let now = Date()
        var due: Set<String> = []
        var arrived: [SidebarRow] = []
        var finishing: [SidebarRow] = []
        for row in rows {
            let over = row.sleepIsOver(at: now)
            guard over || row.sleepsUntilRunEnds else { continue }
            due.insert(row.id)
            if sleepWatch.waking.contains(row.id) { continue }
            if over {
                arrived.append(row)
            } else if !row.panes.contains(where: { replying.contains($0.id) }) {
                finishing.append(row)
            }
        }
        sleepWatch.waking.formIntersection(due)
        sleepWatch.failures = sleepWatch.failures.filter { due.contains($0.key) }
        wakeOnTheirOwn(arrived)
        for row in finishing { confirmReplyEnded(row) }
        scheduleWakeCheck(rows, now: now)
    }

    private func confirmReplyEnded(_ row: SidebarRow) {
        sleepWatch.waking.insert(row.id)
        let session = self.session
        Task {
            let going: Bool
            do {
                going = try await anyRunGoesOn(in: row.panes.map(\.id))
            } catch {
                guard session == self.session else { return }
                return backOff(row.id, session: session)
            }
            guard session == self.session else { return }
            sleepWatch.failures[row.id] = nil
            guard !going else { return recheck(row.id, session: session, after: Self.recheckDelay) }
            sleepWatch.waking.remove(row.id)
            // Read again: the row may have changed while the server answered.
            guard let current = SidebarRow.rows(from: threads).first(where: { $0.id == row.id }),
                  current.sleepsUntilRunEnds,
                  !current.panes.contains(where: { followedReplyThreadIDs.contains($0.id) }) else { return }
            wakeOnTheirOwn([current])
        }
    }

    /// Wakes the rows one after the other; each is held until it is done.
    private func wakeOnTheirOwn(_ rows: [SidebarRow]) {
        guard !rows.isEmpty else { return }
        for row in rows { sleepWatch.waking.insert(row.id) }
        let session = self.session
        Task {
            for row in rows {
                guard session == self.session else { return }
                await wakeOnItsOwn(row, session: session)
            }
        }
    }

    /// Reads the chat from the server first: another device may have woken
    /// it, put it to sleep again or sent a message in it since this list was
    /// read. Only a sleep the server still has as this device saw it is
    /// cleared, with the time it came back so it leads the list, and the
    /// chat is marked unread once, unless it is open.
    private func wakeOnItsOwn(_ row: SidebarRow, session: UUID) async {
        do {
            var onServer: [ChatThread] = []
            for pane in row.panes {
                let json = try await api.send("GET", "/api/chat/threads/\(Self.pathComponent(pane.id))", timeout: 20)
                guard let thread = ChatThread(json: json) else { throw APIError.invalidResponse }
                onServer.append(thread)
            }
            guard session == self.session else { return }
            guard zip(row.panes, onServer).allSatisfy({ $0.sleepsSameWay(as: $1) }) else {
                sleepWatch.waking.remove(row.id)
                sleepWatch.failures[row.id] = nil
                adoptSleep(of: onServer)
                return
            }
            let arrivedAt = Date()
            try await patchSleep(of: row.panes, body: [
                "sleepUntil": NSNull(), "sleepEvent": NSNull(), "updatedAt": arrivedAt.milliseconds,
            ])
            guard session == self.session else { return }
            sleepWatch.failures[row.id] = nil
            setSleep(of: Set(row.panes.map(\.id)), until: nil, runEnd: false, arrivedAt: arrivedAt)
            if row.id != currentThread?.rowID { markUnread(row.panes) }
        } catch APIError.server(let status, _) where status == 404 {
            // Deleted on another device: the list drops it.
            guard session == self.session else { return }
            await refreshThreads()
            backOff(row.id, session: session)
        } catch {
            // Nothing to show for a wake the user did not ask for; tried again later.
            guard session == self.session else { return }
            backOff(row.id, session: session)
        }
    }

    /// Waits longer after each failure in a row: 5 s, 10 s, 20 s… up to 5 minutes.
    private func backOff(_ rowID: String, session: UUID) {
        let failures = (sleepWatch.failures[rowID] ?? 0) + 1
        sleepWatch.failures[rowID] = failures
        let seconds = min(5 << min(failures - 1, 6), Self.longestRetrySeconds)
        recheck(rowID, session: session, after: .seconds(seconds))
    }

    private func recheck(_ rowID: String, session: UUID, after delay: Duration) {
        Task {
            try? await Task.sleep(for: delay)
            guard session == self.session else { return }
            sleepWatch.waking.remove(rowID)
            wakeDueChats(SidebarRow.rows(from: threads), replying: followedReplyThreadIDs)
        }
    }

    /// One timer for the nearest wake time, not a poll. Firing redraws the
    /// list (the chat shows again) and wakes the chat.
    private func scheduleWakeCheck(_ rows: [SidebarRow], now: Date) {
        let due = SleepTime.nextWake(of: rows.filter { $0.isAsleep(at: now) }.map(\.wakesAt), now: now)
        guard due != sleepWatch.timerDue else { return }
        sleepWatch.timer?.cancel()
        sleepWatch.timerDue = due
        guard let due else {
            sleepWatch.timer = nil
            return
        }
        let session = self.session
        sleepWatch.timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(due.timeIntervalSinceNow, 0)))
            guard !Task.isCancelled, let self, session == self.session else { return }
            self.sleepWatch.timerDue = nil
            self.sleepTick += 1
            self.wakeDueChats(SidebarRow.rows(from: self.threads), replying: self.followedReplyThreadIDs)
        }
    }

    /// Whether any pane still has a reply or a deep research run going, by
    /// the server's account. A server without either route has none.
    private func anyRunGoesOn(in threadIDs: [String]) async throws -> Bool {
        for id in threadIDs {
            let query = [URLQueryItem(name: "threadId", value: id)]
            do {
                let json = try await api.send("GET", "/api/inference/chat-runs/active", query: query, timeout: 15)
                if !json["runs"].array.isEmpty { return true }
            } catch APIError.server(let status, _) where status == 404 || status == 405 {}
            guard research.supported else { continue }
            do {
                let json = try await api.send("GET", "/api/chat/research-runs/active", query: query, timeout: 15)
                if !json["runs"].array.isEmpty { return true }
            } catch APIError.server(let status, _) where status == 404 || status == 405 {}
        }
        return false
    }

    // MARK: Writing

    private func patchSleep(of panes: [ChatThread], body: [String: Any]) async throws {
        for pane in panes {
            try await api.send(
                "PATCH", "/api/chat/threads/\(Self.pathComponent(pane.id))", body: body, timeout: 20
            )
        }
    }

    /// `arrivedAt` also stamps the chats as active then and moves them to
    /// the top, as the server orders them.
    private func setSleep(of ids: Set<String>, until: Date?, runEnd: Bool, arrivedAt: Date? = nil) {
        var changed = threads
        for index in changed.indices where ids.contains(changed[index].id) {
            changed[index].sleepUntil = until
            changed[index].sleepsUntilRunEnds = runEnd
            if let arrivedAt { changed[index].updatedAt = arrivedAt }
        }
        if arrivedAt != nil {
            changed = changed.filter { ids.contains($0.id) } + changed.filter { !ids.contains($0.id) }
        }
        if changed != threads { threads = changed }
    }

    /// Takes the server's sleep for chats it changed since the list was read.
    private func adoptSleep(of onServer: [ChatThread]) {
        let byID = Dictionary(onServer.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = threads
        for index in changed.indices {
            guard let server = byID[changed[index].id] else { continue }
            changed[index].sleepUntil = server.sleepUntil
            changed[index].sleepsUntilRunEnds = server.sleepsUntilRunEnds
            changed[index].updatedAt = server.updatedAt
        }
        if changed != threads { threads = changed.sorted { $0.updatedAt > $1.updatedAt } }
    }

    private func restore(_ previous: [ChatThread]) {
        let byID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in threads.indices {
            guard let old = byID[threads[index].id] else { continue }
            threads[index].sleepUntil = old.sleepUntil
            threads[index].sleepsUntilRunEnds = old.sleepsUntilRunEnds
        }
    }
}
