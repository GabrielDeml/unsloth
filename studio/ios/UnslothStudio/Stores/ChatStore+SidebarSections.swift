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

    /// One chat filed into a section (or taken out, with `nil`), shown at
    /// once and saved after the moves before it.
    struct Move: Equatable {
        /// Sent with the write, so the server applies a retried one once.
        let id = UUID().uuidString.lowercased()
        let rowID: String
        let sectionID: String?
    }

    /// The layout as last read from the server; `nil` until it has been read.
    var confirmed: JSONValue?
    var pending: [Move] = []
    var isWriting = false

    /// The sections in the account's order. Ones the order does not name
    /// yet follow, oldest first.
    var sections: [Section] {
        guard let stored = confirmed?["sections"].object else { return [] }
        let order = confirmed?["sectionOrder"].stringArray ?? []
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return stored.compactMap { id, value -> Section? in
            guard let name = value["name"].string else { return nil }
            return Section(id: id, name: name, sort: value["sort"].string ?? "manual", createdAt: value["createdAt"].double ?? 0)
        }
        .sorted { (rank[$0.id] ?? .max, $0.createdAt, $0.id) < (rank[$1.id] ?? .max, $1.createdAt, $1.id) }
    }

    /// The section a chat-list row is filed in, with unsaved moves on top.
    func sectionID(forRow rowID: String) -> String? {
        if let move = pending.last(where: { $0.rowID == rowID }) { return move.sectionID }
        guard let id = confirmed?["sectionByChatId"][rowID].string,
              confirmed?["sections"][id].object != nil else { return nil }
        return id
    }

    /// A section's rows as the web app lists them: by recency, or in a
    /// manual section by its saved order with rows it does not rank yet on
    /// top. `rows` arrive newest first.
    func ordered<Row>(_ rows: [Row], in section: Section, id: (Row) -> String) -> [Row] {
        guard section.sort == "manual" else { return rows }
        let order = confirmed?["rowOrder"][section.id].stringArray ?? []
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return rows.enumerated()
            .sorted { (rank[id($0.element)] ?? -1, $0.offset) < (rank[id($1.element)] ?? -1, $1.offset) }
            .map(\.element)
    }

    /// Body for `POST /api/chat/sidebar-sections` that files one row, in the
    /// web app's compact form: both layouts carry the sections and their
    /// order, and only the row that moves. The server merges the change into
    /// whatever other devices saved since `base` was read.
    static func editBody(base: JSONValue, move: Move, now: Date) -> [String: Any] {
        let sections = base["sections"].object ?? [:]
        let previous = base["sectionByChatId"][move.rowID].string
        // The sections a row leaves or joins count as changed, as in the web app.
        var touched = sections
        for id in [previous, move.sectionID].compactMap({ $0 }) {
            guard case .object(var section)? = touched[id] else { continue }
            section["modifiedAt"] = .number(Double(now.milliseconds))
            touched[id] = .object(section)
        }
        func layout(_ sections: [String: JSONValue], filing sectionID: String?) -> [String: Any] {
            [
                "sections": sections.mapValues(\.any),
                "sectionOrder": base["sectionOrder"].stringArray,
                "sectionByChatId": sectionID.map { [move.rowID: $0] } ?? [String: String](),
                "sectionByProjectId": [String: String](),
                "sectionByPageId": [String: String](),
                "rowOrder": [String: [String]](),
            ]
        }
        return [
            "operationId": move.id,
            "base": layout(sections, filing: previous),
            "layout": layout(touched, filing: move.sectionID),
            "orderMoves": [Any](),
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

    /// Reads the server's layout. Skipped while a move is being saved: its
    /// answer brings the newer layout. A server without sections offers none.
    func loadSidebarSections() async {
        guard sidebarSections.pending.isEmpty, !sidebarSections.isWriting else { return }
        let session = self.session
        guard let json = try? await api.send("GET", "/api/chat/sidebar-sections", timeout: 20),
              session == self.session, sidebarSections.pending.isEmpty, !sidebarSections.isWriting,
              json.object != nil else { return }
        sidebarSections.confirmed = json
    }

    /// Files a chat-list row in a section, or takes it out with `nil`.
    func move(_ thread: ChatThread, toSection sectionID: String?) {
        guard sidebarSections.confirmed != nil,
              sidebarSections.sectionID(forRow: thread.rowID) != sectionID else { return }
        sidebarSections.pending.append(SidebarSections.Move(rowID: thread.rowID, sectionID: sectionID))
        Haptics.tap()
        guard !sidebarSections.isWriting else { return }
        sidebarSections.isWriting = true
        Task { await saveSectionMoves() }
    }

    /// Saves queued moves one at a time, each against the layout the one
    /// before it returned.
    private func saveSectionMoves() async {
        let session = self.session
        var failed = false
        while session == self.session, let move = sidebarSections.pending.first {
            if let base = sidebarSections.confirmed {
                do {
                    let json = try await api.send(
                        "POST", "/api/chat/sidebar-sections",
                        body: SidebarSections.editBody(base: base, move: move, now: Date()), timeout: 20
                    )
                    guard session == self.session else { return }
                    if json.object != nil { sidebarSections.confirmed = json }
                } catch {
                    guard session == self.session else { return }
                    report(error, prefix: "Couldn't move the chat. ")
                    failed = true
                }
            }
            sidebarSections.pending.removeAll { $0.id == move.id }
        }
        guard session == self.session else { return }
        sidebarSections.isWriting = false
        // A move that did not save is dropped; show the server's layout again.
        if failed { await loadSidebarSections() }
    }
}
