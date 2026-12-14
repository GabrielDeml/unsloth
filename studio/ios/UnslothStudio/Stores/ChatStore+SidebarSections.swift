// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The sections (folders) made in the web app's chat list and the chats
/// filed in them, stored on the server as one layout every device shares.
struct SidebarSections: Equatable {
    struct Section: Identifiable, Equatable {
        let id: String
        let name: String
        /// "manual" keeps the order chats were dragged into; "updated" is by recency.
        let sort: String
        let createdAt: Double
    }

    /// One change to the layout, shown at once and saved after the ones
    /// before it.
    struct Edit: Equatable {
        enum Change: Equatable {
            /// Files chat-list rows in a section, or takes them out with `nil`.
            case file(rowIDs: [String], sectionID: String?)
            /// Makes a section, and files the rows given in it.
            case create(sectionID: String, name: String, rowIDs: [String])
            case rename(sectionID: String, name: String)
            case remove(sectionID: String)
            /// Places a section just above or below another one.
            case reorder(sectionID: String, targetID: String, below: Bool)
        }

        /// Sent with the write, so the server applies a retried one once.
        let id = UUID().uuidString.lowercased()
        let change: Change
        let date = Date()
        /// The filed rows that were pinned and lose their pins, as in the web app.
        var unpins: [String] = []

        /// What a failed save says before the server's reason.
        var failure: String {
            switch change {
            case let .file(rowIDs, _): rowIDs.count == 1 ? "Couldn't move the chat. " : "Couldn't move the chats. "
            case .create: "Couldn't create the section. "
            case .rename: "Couldn't rename the section. "
            case .remove: "Couldn't remove the section. "
            case .reorder: "Couldn't move the section. "
            }
        }

        /// The rows this edit files that also lose their pins, and where,
        /// when the filing still lands in `layout`.
        func unpinFilings(in layout: JSONValue) -> [(rowID: String, sectionID: String)] {
            let sectionID: String
            switch change {
            case let .file(_, id?), let .create(id, _, _): sectionID = id
            default: return []
            }
            let chats = applied(to: layout)["sectionByChatId"]
            return unpins.filter { chats[$0].string == sectionID }.map { ($0, sectionID) }
        }

        /// `layout` with this change made as the web app makes it.
        /// Unchanged when the sections it names are gone.
        func applied(to layout: JSONValue) -> JSONValue {
            guard case .object(var root) = layout else { return layout }
            var sections = layout["sections"].object ?? [:]
            var chats = layout["sectionByChatId"].object ?? [:]
            let now = JSONValue.number(Double(date.milliseconds))
            // The sections a row leaves or joins count as changed, as in the web app.
            func touch(_ id: String?) {
                guard let id, case .object(var section)? = sections[id] else { return }
                section["modifiedAt"] = now
                sections[id] = .object(section)
            }
            func file(_ rowID: String, in sectionID: String?) {
                touch(chats[rowID]?.string)
                touch(sectionID)
                chats[rowID] = sectionID.map(JSONValue.string)
            }
            var order = SidebarSections.savedOrder(of: layout)
            switch change {
            case let .file(rowIDs, sectionID):
                if let sectionID, sections[sectionID] == nil { return layout }
                // Rows already there are left as they are, as in the web app.
                for rowID in rowIDs where chats[rowID]?.string != sectionID {
                    file(rowID, in: sectionID)
                }
            case let .create(sectionID, name, rowIDs):
                // Above the other sections, as in the web app.
                let at = order.firstIndex { sections[$0] != nil } ?? (order.firstIndex(of: "pinned") ?? -1) + 1
                order.insert(sectionID, at: at)
                sections[sectionID] = .object([
                    "name": .string(name), "sort": .string("manual"), "createdAt": now, "modifiedAt": now,
                ])
                for rowID in rowIDs { file(rowID, in: sectionID) }
            case let .rename(sectionID, name):
                guard case .object(var section)? = sections[sectionID], section["name"]?.string != name else { return layout }
                section["name"] = .string(name)
                section["modifiedAt"] = now
                sections[sectionID] = .object(section)
            case let .remove(sectionID):
                // Its chats go back to the list: the server unfiles them.
                guard sections[sectionID] != nil else { return layout }
                sections[sectionID] = nil
                order.removeAll { $0 == sectionID }
            case let .reorder(sectionID, targetID, below):
                guard sectionID != targetID, order.contains(sectionID), order.contains(targetID) else { return layout }
                order.removeAll { $0 == sectionID }
                order.insert(sectionID, at: order.firstIndex(of: targetID)! + (below ? 1 : 0))
            }
            root["sections"] = .object(sections)
            root["sectionByChatId"] = .object(chats)
            root["sectionOrder"] = .array(order.map(JSONValue.string))
            return .object(root)
        }
    }

    /// The layout as last read from the server; `nil` until it has been read.
    var confirmed: JSONValue?
    var pending: [Edit] = []
    var isWriting = false

    /// The layout with unsaved edits on top.
    var shown: JSONValue? {
        confirmed.map { pending.reduce($0) { $1.applied(to: $0) } }
    }

    /// The sections in the account's order. Ones the order does not name
    /// yet follow, oldest first.
    var sections: [Section] { Self.sections(in: shown) }

    private static func sections(in layout: JSONValue?) -> [Section] {
        guard let stored = layout?["sections"].object else { return [] }
        let order = layout?["sectionOrder"].stringArray ?? []
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return stored.compactMap { id, value -> Section? in
            guard let name = value["name"].string else { return nil }
            return Section(id: id, name: name, sort: value["sort"].string ?? "manual", createdAt: value["createdAt"].double ?? 0)
        }
        .sorted { (rank[$0.id] ?? .max, $0.createdAt, $0.id) < (rank[$1.id] ?? .max, $1.createdAt, $1.id) }
    }

    /// The section a chat-list row is filed in, with unsaved edits on top.
    func sectionID(forRow rowID: String) -> String? {
        let layout = shown
        guard let id = layout?["sectionByChatId"][rowID].string,
              layout?["sections"][id].object != nil else { return nil }
        return id
    }

    /// The order the web app saves: Pinned, every section, then Projects,
    /// with sections it does not name yet just above Projects.
    static func savedOrder(of layout: JSONValue) -> [String] {
        let ids = sections(in: layout).map(\.id)
        let valid = Set(ids + ["pinned", "projects"])
        var order: [String] = []
        for key in layout["sectionOrder"].stringArray where valid.contains(key) && !order.contains(key) {
            order.append(key)
        }
        if !order.contains("pinned") { order.insert("pinned", at: 0) }
        for id in ids where !order.contains(id) {
            order.insert(id, at: order.firstIndex(of: "projects") ?? order.endIndex)
        }
        if !order.contains("projects") { order.append("projects") }
        return order
    }

    /// A section name as the web app keeps it: spaces collapsed, at most 60
    /// characters.
    static func cleanName(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(String.UnicodeScalarView(words.unicodeScalars.prefix(60)))
            .trimmingCharacters(in: .whitespaces)
    }

    /// A section's rows as the web app lists them: by recency, or in a
    /// manual section by its saved order with rows it does not rank yet on
    /// top. `rows` arrive newest first.
    func ordered<Row>(_ rows: [Row], in section: Section, id: (Row) -> String) -> [Row] {
        guard section.sort == "manual" else { return rows }
        let order = shown?["rowOrder"][section.id].stringArray ?? []
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return rows.enumerated()
            .sorted { (rank[id($0.element)] ?? -1, $0.offset) < (rank[id($1.element)] ?? -1, $1.offset) }
            .map(\.element)
    }

    /// Body for `POST /api/chat/sidebar-sections` that makes one edit, in
    /// the web app's compact form: both layouts carry the sections and their
    /// order, and only the rows that move. The server merges the change into
    /// whatever other devices saved since `base` was read.
    static func editBody(base: JSONValue, edit: Edit) -> [String: Any] {
        let layout = edit.applied(to: base)
        let before = base["sectionByChatId"].object ?? [:]
        let after = layout["sectionByChatId"].object ?? [:]
        var moved = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        let unpins = edit.unpinFilings(in: base)
        // Sent even when a row was filed there already, so the server files
        // it back there however other devices moved it since.
        moved.formUnion(unpins.map(\.rowID))
        func compact(_ layout: JSONValue, _ chats: [String: JSONValue]) -> [String: Any] {
            [
                "sections": (layout["sections"].object ?? [:]).mapValues(\.any),
                "sectionOrder": savedOrder(of: layout),
                "sectionByChatId": chats.filter { moved.contains($0.key) }.mapValues(\.any),
                "sectionByProjectId": [String: String](),
                "sectionByPageId": [String: String](),
                "rowOrder": [String: [String]](),
            ]
        }
        var orderMoves: [Any] = []
        if case let .reorder(sectionID, targetID, below) = edit.change {
            orderMoves = [[
                "sectionId": NSNull(), "id": sectionID, "targetId": targetID, "edge": below ? "bottom" : "top",
            ] as [String: Any]]
        }
        for unpin in unpins {
            orderMoves.append([
                "sectionId": unpin.sectionID, "id": unpin.rowID, "targetId": NSNull(), "edge": "bottom",
                "afterUnpin": true, "unpinKind": "chat",
            ] as [String: Any])
        }
        return [
            "operationId": edit.id,
            "base": compact(base, before),
            "layout": compact(layout, after),
            "orderMoves": orderMoves,
        ]
    }
}

extension ChatStore {
    /// Reads the parts of the chat list kept apart from the threads.
    func loadListLayout() async {
        async let sections: Void = loadSidebarSections()
        async let characters: Void = loadCharacterChats()
        async let projects: Void = loadProjects()
        _ = await (sections, characters, projects)
    }

    /// Reads the server's layout. Skipped while an edit is being saved: its
    /// answer brings the newer layout. A server without sections offers none.
    func loadSidebarSections() async {
        guard sidebarSections.pending.isEmpty, !sidebarSections.isWriting else { return }
        let session = self.session
        guard let json = try? await api.send("GET", "/api/chat/sidebar-sections", timeout: 20),
              session == self.session, sidebarSections.pending.isEmpty, !sidebarSections.isWriting,
              json.object != nil else { return }
        sidebarSections.confirmed = json
    }

    /// Files a chat-list row in a section, or takes it out with `nil`. A
    /// pinned chat filed in a section loses its pin, as in the web app, or
    /// Pinned keeps showing it; filing it in its own section brings it back there.
    func move(_ thread: ChatThread, toSection sectionID: String?) {
        move([SidebarRow(panes: [thread])], toSection: sectionID)
    }

    /// Files chat-list rows in a section, or takes them out with `nil`, each
    /// as `move(_:toSection:)` files one, in one write.
    func move(_ rows: [SidebarRow], toSection sectionID: String?) {
        let pinned = sectionID == nil ? [] : rows.map(\.thread).filter(isPinned)
        let moving = rows.filter { row in
            pinned.contains { $0.rowID == row.id } || sidebarSections.sectionID(forRow: row.id) != sectionID
        }
        guard !moving.isEmpty else { return }
        if editSections(.file(rowIDs: moving.map(\.id), sectionID: sectionID), unpins: pinned.map(\.rowID)) {
            setPinned(pinned, false)
        }
    }

    /// Makes a section, as the web app's "New section", and files the row in it.
    func move(_ thread: ChatThread, toNewSection name: String) {
        move([SidebarRow(panes: [thread])], toNewSection: name)
    }

    /// Makes a section, as the web app's "New section", and files the rows in it.
    func move(_ rows: [SidebarRow], toNewSection name: String) {
        let name = SidebarSections.cleanName(name)
        guard !name.isEmpty else { return }
        let pinned = rows.map(\.thread).filter(isPinned)
        let change = SidebarSections.Edit.Change.create(
            sectionID: UUID().uuidString.lowercased(), name: name, rowIDs: rows.map(\.id)
        )
        if editSections(change, unpins: pinned.map(\.rowID)) {
            setPinned(pinned, false)
        }
    }

    /// Makes an empty section, as the web app's "New section".
    func createSection(named name: String) {
        let name = SidebarSections.cleanName(name)
        guard !name.isEmpty else { return }
        editSections(.create(sectionID: UUID().uuidString.lowercased(), name: name, rowIDs: []))
    }

    /// Opens a new chat that is filed in a section once its first message
    /// gives it an id, as the web app's New chat in a section.
    func newChat(inSection sectionID: String) {
        newChat()
        newChatSectionID = sectionID
    }

    /// Files the chats started from a section's New chat that the server now
    /// has, so a chat that never reached it leaves nothing in the layout.
    /// One deleted or archived meanwhile, or filed elsewhere, is let go.
    func fileCreatedChats() {
        for (threadID, sectionID) in sectionsAwaitingChats where !unsyncedThreadIDs.contains(threadID) {
            sectionsAwaitingChats[threadID] = nil
            guard let thread = threads.first(where: { $0.id == threadID }),
                  sidebarSections.sectionID(forRow: thread.rowID) == nil else { continue }
            move(thread, toSection: sectionID)
        }
    }

    func renameSection(_ sectionID: String, to name: String) {
        let name = SidebarSections.cleanName(name)
        guard !name.isEmpty else { return }
        editSections(.rename(sectionID: sectionID, name: name))
    }

    /// Removes a section; its chats go back to the list, as in the web app.
    func removeSection(_ sectionID: String) {
        editSections(.remove(sectionID: sectionID))
    }

    /// Places a section just above or below another one.
    func moveSection(_ sectionID: String, to targetID: String, below: Bool) {
        editSections(.reorder(sectionID: sectionID, targetID: targetID, below: below))
    }

    /// False when the server's layout has not been read, so nothing changed.
    @discardableResult
    private func editSections(_ change: SidebarSections.Edit.Change, unpins: [String] = []) -> Bool {
        guard sidebarSections.confirmed != nil else { return false }
        sidebarSections.pending.append(SidebarSections.Edit(change: change, unpins: unpins))
        Haptics.tap()
        guard !sidebarSections.isWriting else { return true }
        sidebarSections.isWriting = true
        Task { await saveSectionEdits() }
        return true
    }

    /// Saves queued edits one at a time, each against the layout the one
    /// before it returned.
    private func saveSectionEdits() async {
        let session = self.session
        var failed = false
        while session == self.session, let edit = sidebarSections.pending.first {
            // An edit whose sections are gone by now changes nothing.
            if let base = sidebarSections.confirmed, edit.applied(to: base) != base || !edit.unpinFilings(in: base).isEmpty {
                do {
                    let json = try await api.send(
                        "POST", "/api/chat/sidebar-sections",
                        body: SidebarSections.editBody(base: base, edit: edit), timeout: 20
                    )
                    guard session == self.session else { return }
                    if json.object != nil { sidebarSections.confirmed = json }
                } catch {
                    guard session == self.session else { return }
                    report(error, prefix: edit.failure)
                    failed = true
                }
            }
            sidebarSections.pending.removeAll { $0.id == edit.id }
        }
        guard session == self.session else { return }
        sidebarSections.isWriting = false
        // An edit that did not save is dropped; show the server's layout again.
        if failed { await loadSidebarSections() }
    }
}
