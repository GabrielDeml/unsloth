// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A project. Its chats get its instructions, documents and files; the
/// phone lists, makes, renames and deletes them, starts chats in them and
/// moves chats in and out. Its instructions and sources are edited in
/// ChatStore+ProjectDetails.
struct ChatProject: Identifiable, Equatable {
    /// The longest name the web app's project dialogs take.
    static let nameLimit = 120

    let id: String
    var name: String
    let updatedAt: Date
    /// The project's newest chat, as the server last saw it.
    let lastActivityAt: Date?

    init?(json: JSONValue) {
        guard let id = json["id"].string, !id.isEmpty, json["archived"].bool != true else { return nil }
        self.id = id
        let name = json["name"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = name.isEmpty ? "Untitled project" : name
        updatedAt = Date(milliseconds: json["updatedAt"].double ?? json["createdAt"].double) ?? .distantPast
        lastActivityAt = Date(milliseconds: json["lastActivityAt"].double)
    }

    /// Projects most recently used first, as the web sidebar lists them: by
    /// their own last edit or their newest chat, whichever is later.
    static func byActivity(_ projects: [ChatProject], threads: [ChatThread]) -> [ChatProject] {
        var newest: [String: Date] = [:]
        for thread in threads {
            guard let id = thread.projectID else { continue }
            newest[id] = max(newest[id] ?? .distantPast, thread.updatedAt)
        }
        func activity(_ project: ChatProject) -> Date {
            max(project.updatedAt, project.lastActivityAt ?? .distantPast, newest[project.id] ?? .distantPast)
        }
        return projects.enumerated()
            .sorted { (activity($0.element), -$0.offset) > (activity($1.element), -$1.offset) }
            .map(\.element)
    }
}

extension ChatStore {
    /// Reads the account's projects. A server without projects has none, so
    /// nothing about them shows; a failed read keeps what was known.
    func loadProjects() async {
        let session = self.session
        let json: JSONValue
        do {
            json = try await api.send(
                "GET", "/api/chat/projects",
                query: [URLQueryItem(name: "include_archived", value: "false")], timeout: 20
            )
        } catch APIError.server(let status, _) where status == 404 || status == 405 {
            guard session == self.session else { return }
            projects = []
            newChatProjectID = nil
            hasProjects = false
            return
        } catch {
            return
        }
        guard session == self.session, case .array(let listed) = json["projects"] else { return }
        hasProjects = true
        let read = listed.compactMap(ChatProject.init(json:))
        if read != projects { projects = read }
        // A project deleted elsewhere no longer takes the new chat on screen.
        if let id = newChatProjectID, !read.contains(where: { $0.id == id }) { newChatProjectID = nil }
    }

    func project(id: String?) -> ChatProject? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    /// The project the new chat on screen will start in.
    var newChatProject: ChatProject? {
        currentThreadID == nil ? project(id: newChatProjectID) : nil
    }

    /// Opens a new chat in a project: its first message creates the chat
    /// there, so the project's instructions and documents apply from the start.
    func newChat(inProject projectID: String) {
        newChat()
        newChatProjectID = projectID
        // Whether the project has documents decides what the Tools menu offers.
        projectRead(projectID)
    }

    /// The server can only move a chat it has.
    func canMoveToProject(_ thread: ChatThread) -> Bool {
        !unsyncedThreadIDs.contains(thread.id)
    }

    /// Moves a chat-list row (both panes of a compare chat) into a project,
    /// or out of its project with `nil`. Shown at once, put back if the
    /// server refuses.
    func move(_ panes: [ChatThread], toProject projectID: String?) {
        let ids = Set(panes.filter(canMoveToProject).map(\.id))
        let previous = threads.filter { ids.contains($0.id) }.map { ($0.id, $0.projectID) }
        guard !previous.isEmpty, previous.contains(where: { $0.1 != projectID }) else { return }
        setProject(projectID, of: ids)
        Haptics.tap()
        let section = panes.first.flatMap { sidebarSections.sectionID(forRow: $0.rowID) }
        let session = self.session
        let body: [String: Any] = ["projectId": projectID.map { $0 as Any } ?? NSNull()]
        Task {
            do {
                for (id, _) in previous {
                    try await api.send(
                        "PATCH", "/api/chat/threads/\(Self.pathComponent(id))", body: body, timeout: 20
                    )
                }
                guard session == self.session else { return }
                // A reply sent next reads what the project adds.
                if let projectID { projectRead(projectID) }
                // As in the web app, a chat that joined a project leaves its
                // section, so it shows under the project: only once the move
                // has landed, and not if it was filed again meanwhile.
                if projectID != nil, let section, let row = panes.first, !isPinned(row),
                   sidebarSections.sectionID(forRow: row.rowID) == section {
                    move(row, toSection: nil)
                }
            } catch {
                guard session == self.session else { return }
                for (id, project) in previous { setProject(project, of: [id]) }
                report(error, prefix: "Couldn't move the chat. ")
                // The project may be gone; the list says so.
                if case APIError.server(404, _) = error { await loadProjects() }
            }
        }
    }

    /// Makes a project as the web app's "Create project" does: no
    /// instructions or files yet. Returns it once the server has saved it.
    func createProject(named name: String) async -> ChatProject? {
        let name = Self.projectName(name)
        guard !name.isEmpty else { return nil }
        let now = Date().milliseconds
        let body: [String: Any] = [
            "id": UUID().uuidString.lowercased(), "name": name, "instructions": "",
            "archived": false, "createdAt": now, "updatedAt": now,
        ]
        let session = self.session
        do {
            let json = try await api.send("POST", "/api/chat/projects", body: body, timeout: 20)
            guard session == self.session else { return nil }
            guard let created = ChatProject(json: json) else {
                await loadProjects()
                return nil
            }
            projects.removeAll { $0.id == created.id }
            projects.append(created)
            // A list read sent before the project was saved would drop it again.
            await loadProjects()
            return created
        } catch {
            guard session == self.session else { return nil }
            report(error, prefix: "Couldn't create the project. ")
            return nil
        }
    }

    /// Renames a project: shown at once, put back if the server refuses.
    func rename(_ project: ChatProject, to name: String) async {
        let name = Self.projectName(name)
        guard !name.isEmpty, name != project.name else { return }
        setName(name, ofProject: project.id)
        let session = self.session
        do {
            try await api.send(
                "PATCH", "/api/chat/projects/\(Self.pathComponent(project.id))",
                body: ["name": name, "updatedAt": Date().milliseconds], timeout: 20
            )
            guard session == self.session else { return }
            // The rename counts as use, so the project moves up the list.
            await loadProjects()
        } catch {
            guard session == self.session else { return }
            if self.project(id: project.id)?.name == name { setName(project.name, ofProject: project.id) }
            report(error, prefix: "Couldn't rename the project. ")
            if case APIError.server(404, _) = error { await loadProjects() }
        }
    }

    /// Deletes a project and, as on the server, every chat in it. They leave
    /// the list at once and come back if the server refuses. `deletingFiles`
    /// also removes the project's workspace folder, as the web app offers.
    func delete(_ project: ChatProject, deletingFiles: Bool) async {
        let members = threads.filter { $0.projectID == project.id }
        let ids = Set(members.map(\.id))
        // As when deleting chats: a reply still streaming into them is dropped.
        deletedThreadIDs.formUnion(ids)
        unsyncedThreadIDs.subtract(ids)
        for id in ids { abandonReplies(in: id) }
        if let currentThreadID, ids.contains(currentThreadID) { newChat() }
        if newChatProjectID == project.id { newChatProjectID = nil }
        threads.removeAll { ids.contains($0.id) }
        projects.removeAll { $0.id == project.id }
        let session = self.session
        do {
            try await api.send(
                "DELETE", "/api/chat/projects/\(Self.pathComponent(project.id))",
                query: deletingFiles ? [URLQueryItem(name: "delete_files", value: "true")] : []
            )
            guard session == self.session else { return }
            // A list read while the delete was out may have brought it back.
            projects.removeAll { $0.id == project.id }
            if newChatProjectID == project.id { newChatProjectID = nil }
            unsavedMessages = unsavedMessages.filter { !ids.contains($0.value.threadID) }
            for id in ids {
                drafts.remove(for: id)
                compaction.forget(id)
                _ = followUps.take(id)
                branchHeads.remove(for: id)
            }
            forgetUnread(keeping: unreadThreadIDs.subtracting(ids))
        } catch {
            guard session == self.session else { return }
            deletedThreadIDs.subtract(ids)
            // A list read meanwhile may already have them back.
            let listed = Set(threads.map(\.id))
            threads = (threads + members.filter { !listed.contains($0.id) }).sorted { $0.updatedAt > $1.updatedAt }
            if !projects.contains(where: { $0.id == project.id }) { projects.append(project) }
            report(error, prefix: "Couldn't delete the project. ")
            // Gone already, perhaps from another device, or the server
            // removed the chats before it failed, as the web app allows for.
            if case APIError.server = error { await refreshThreads() }
        }
    }

    /// A name as the web app saves it: trimmed, and no longer than its field takes.
    private static func projectName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ChatProject.nameLimit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func setName(_ name: String, ofProject id: String) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[index].name = name
    }

    private func setProject(_ projectID: String?, of ids: Set<String>) {
        for index in threads.indices where ids.contains(threads[index].id) {
            threads[index].projectID = projectID
        }
    }

    /// Saves a new chat on the server. A project deleted since the chat was
    /// started no longer takes it; the chat is then saved outside it, so the
    /// message is not lost.
    func createOnServer(_ thread: ChatThread) async throws -> JSONValue {
        do {
            return try await api.send("POST", "/api/chat/threads", body: thread.creationPayload)
        } catch APIError.server(404, _) where thread.projectID != nil {
            var plain = thread
            plain.projectID = nil
            setProject(nil, of: [thread.id])
            return try await api.send("POST", "/api/chat/threads", body: plain.creationPayload)
        }
    }
}
