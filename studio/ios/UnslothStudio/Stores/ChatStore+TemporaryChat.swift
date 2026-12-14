// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The ids of the temporary chats this device made, by server and account,
/// kept until their delete reached the server.
enum TemporaryChats {
    private static let defaultsKey = "chat.temporary"

    static func ids(in scope: String) -> Set<String> {
        Set(saved[scope] ?? [])
    }

    /// Every scope's: ids this device made, so hiding them anywhere is safe.
    static var all: Set<String> {
        Set(saved.values.joined())
    }

    /// Deleted by the Delete action instead.
    static func forget(_ ids: Set<String>) {
        for scope in saved.keys { update(scope) { $0.subtract(ids) } }
    }

    static func update(_ scope: String, _ change: (inout Set<String>) -> Void) {
        var all = saved
        var ids = Set(all[scope] ?? [])
        change(&ids)
        all[scope] = ids.isEmpty ? nil : Array(ids)
        UserDefaults.standard.set(all, forKey: defaultsKey)
    }

    private static var saved: [String: [String]] {
        UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String]] ?? [:]
    }
}

/// Temporary chats. Unlike the web app's, which is never written to the
/// server, this is an ordinary chat that the phone deletes as soon as it is
/// left, unless it is saved to history; until then it is hidden from this
/// device's lists, has memory off and gets no title. Its id is noted on the
/// device before the server has the chat, so one left by a killed app, or
/// whose delete failed, is deleted later.
extension ChatStore {
    var openChatIsTemporary: Bool {
        startingTemporaryChat != nil || currentThreadID.map(temporaryThreadIDs.contains) == true
    }

    func isTemporary(_ thread: ChatThread) -> Bool {
        temporaryThreadIDs.contains(thread.id)
    }

    /// The chats this device lists: all but its temporary ones.
    var listedThreads: [ChatThread] {
        temporaryThreadIDs.isEmpty ? threads : threads.filter { !temporaryThreadIDs.contains($0.id) }
    }

    func startTemporaryChat() async {
        newChat()
        let session = self.session
        var thread = ChatThread(title: "Temporary chat", modelID: modelRecord?.id ?? "")
        thread.modelGgufVariant = modelRecord?.variant
        thread.settings = newChatSnapshot()
        startingTemporaryChat = thread.id
        guard let scope = await temporaryChatScope() else {
            guard startingTemporaryChat == thread.id else { return }
            startingTemporaryChat = nil
            banner = "Couldn't start a temporary chat. Check the connection and try again."
            return
        }
        TemporaryChats.update(scope) { $0.insert(thread.id) }
        temporaryThreadIDs.insert(thread.id)
        do {
            _ = try await createOnServer(thread)
            // The chat's Memory switch, which the server keeps only for a saved chat.
            do {
                try await api.send(
                    "PUT", "/api/settings/learned-memory",
                    query: [URLQueryItem(name: "thread_id", value: thread.id)],
                    body: ["thread_enabled": false], timeout: 20
                )
            } catch APIError.server(let status, _) where [404, 405, 422].contains(status) {
                // An older server, without memory or its per-chat switch.
            }
        } catch {
            // Signed out or another server: its id stays for that account's next launch.
            guard session == self.session else { return }
            if startingTemporaryChat == thread.id {
                startingTemporaryChat = nil
                report(error, prefix: "Couldn't start a temporary chat. ")
            }
            await purgeTemporaryChats([thread.id], scope: scope)
            return
        }
        guard session == self.session else { return }
        // Another chat was opened, or a new one started, meanwhile.
        guard startingTemporaryChat == thread.id else {
            await purgeTemporaryChats([thread.id], scope: scope)
            return
        }
        threads.insert(thread, at: 0)
        open(thread)
    }

    /// Called before another chat replaces the open one: a temporary chat
    /// stops its reply and is deleted, with no confirmation or undo.
    @discardableResult
    func leaveTemporaryChat() -> Task<Void, Never>? {
        startingTemporaryChat = nil
        guard let id = currentThreadID, let scope = temporaryScope,
              TemporaryChats.ids(in: scope).contains(id) else { return nil }
        deletedThreadIDs.insert(id)
        abandonReplies(in: id)
        threads.removeAll { $0.id == id }
        drafts.remove(for: id)
        compaction.forget(id)
        _ = followUps.take(id)
        branchHeads.remove(for: id)
        return Task { await purgeTemporaryChats([id], scope: scope) }
    }

    /// Keeps the open temporary chat, as the web app's Save chat to history:
    /// from then on it is an ordinary chat, listed, with memory as any chat
    /// has it, and titled as a new chat is.
    func saveTemporaryChat(_ thread: ChatThread) async {
        guard thread.id == currentThreadID, isTemporary(thread), let scope = temporaryScope,
              TemporaryChats.ids(in: scope).contains(thread.id) else { return }
        let question = messages.first { $0.role == .user }?.text ?? ""
        let reply = messages.first { $0.role == .assistant }?.text
        // Kept from here on: leaving it, or a relaunch, no longer deletes it.
        TemporaryChats.update(scope) { $0.remove(thread.id) }
        Haptics.success()
        // Best effort: on failure the chat's Memory switch shows it is still off.
        _ = try? await api.send(
            "PUT", "/api/settings/learned-memory",
            query: [URLQueryItem(name: "thread_id", value: thread.id)],
            body: ["thread_enabled": true], timeout: 20
        )
        // Listed only now, so the menu reads the Memory switch as just set.
        guard scope == temporaryScope else { return }
        temporaryThreadIDs.remove(thread.id)
        guard !deletedThreadIDs.contains(thread.id),
              let index = threads.firstIndex(where: { $0.id == thread.id }) else { return }

        let previous = threads[index].title
        let title = Self.provisionalTitle(from: question)
        threads[index].title = title
        _ = try? await api.send(
            "PATCH", "/api/chat/threads/\(Self.pathComponent(thread.id))",
            body: ["title": title, "expectedTitle": previous]
        )
        if let reply { await generateTitle(for: thread.id, question: question, reply: reply) }
    }

    /// At launch and on return to the app: deletes this account's temporary
    /// chats left behind (already hidden, see `start()`).
    func restoreTemporaryChats() async {
        guard !TemporaryChats.all.isEmpty, let scope = await temporaryChatScope() else { return }
        await purgeTemporaryChats(scope: scope)
    }

    func forgetTemporaryChats(_ ids: Set<String>) {
        TemporaryChats.forget(ids)
        temporaryThreadIDs.subtract(ids)
    }

    /// Deletes this device's temporary chats (all but the open one when
    /// `chosen` is nil), with the Delete action's call. Ids it could not
    /// delete are kept for the next launch or return to the app.
    func purgeTemporaryChats(_ chosen: Set<String>? = nil, scope: String? = nil) async {
        guard let scope = scope ?? temporaryScope else { return }
        let saved = TemporaryChats.ids(in: scope)
        let ids = (chosen.map(saved.intersection) ?? saved)
            .subtracting([currentThreadID, startingTemporaryChat].compactMap { $0 })
        guard !ids.isEmpty else { return }
        do {
            try await api.send(
                "DELETE", "/api/chat/threads", body: ["ids": Array(ids), "delete_files": true], timeout: 20
            )
        } catch {
            return
        }
        TemporaryChats.update(scope) { $0.subtract(ids) }
        guard scope == temporaryScope else { return }
        deletedThreadIDs.formUnion(ids)
        threads.removeAll { ids.contains($0.id) }
        temporaryThreadIDs.subtract(ids)
        forgetUnread(keeping: unreadThreadIDs.subtracting(ids))
    }

    /// The server and account the ids are kept under.
    func temporaryChatScope() async -> String? {
        if let temporaryScope { return temporaryScope }
        guard let origin = await api.origin else { return nil }
        let session = self.session
        let account: String
        do {
            account = try await api.send("GET", "/api/auth/account", timeout: 20)["account_id"].string ?? ""
        } catch APIError.server(404, _) {
            account = "" // An older server, with a single account.
        } catch {
            return nil
        }
        guard session == self.session else { return nil }
        temporaryScope = origin + " " + account
        return temporaryScope
    }
}
