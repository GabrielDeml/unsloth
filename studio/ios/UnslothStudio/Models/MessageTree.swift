// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The shape of a stored conversation. The web UI keeps every version of a
/// conversation (edited questions, regenerated or continued replies) as a
/// tree linked by `parentId`; one path through it is shown at a time. The
/// rules here follow the web app's, so both open a chat on the same branch
/// and count the same versions.
struct MessageTree {
    /// Stored order: time, then role (a reply stamped in the same
    /// millisecond as its question still follows it), then id.
    private(set) var ordered: [String] = []
    private var roles: [String: MessageRole] = [:]
    private var order: [String: Int] = [:]
    private var parentOf: [String: String] = [:]
    private var children: [String: [String]] = [:]
    /// Children of the root are kept under this key.
    private static let root = ""

    init(_ all: [ChatMessage]) {
        var unique: [ChatMessage] = []
        for message in all.sorted(by: Self.storedOrder) where roles[message.id] == nil {
            roles[message.id] = message.role
            unique.append(message)
        }
        // Rows written before parent links existed chain to the row before
        // them, until the first recorded parent. A recorded parent that no
        // longer exists also chains to the row before it, so one lost link
        // cannot hide the rest of the conversation.
        var previousID: String?
        var sawRecordedParent = false
        for (index, message) in unique.enumerated() {
            ordered.append(message.id)
            order[message.id] = index
            var parent: String?
            if let recorded = message.parentID {
                sawRecordedParent = true
                parent = roles[recorded] != nil ? recorded : previousID
            } else if !sawRecordedParent {
                parent = previousID
            }
            previousID = message.id
            if let parent, parent != message.id {
                parentOf[message.id] = parent
                children[parent, default: []].append(message.id)
            } else {
                children[Self.root, default: []].append(message.id)
            }
        }
    }

    func contains(_ id: String) -> Bool { order[id] != nil }

    func parent(of id: String) -> String? { parentOf[id] }

    /// Children of a message (or of the root for `nil`), in stored order.
    func children(of id: String?) -> [String] { children[id ?? Self.root] ?? [] }

    /// The versions of a message: every child of its parent, in stored order,
    /// as the web's version picker counts them. System rows are never shown.
    func versions(of id: String) -> [String] {
        children(of: parentOf[id]).filter { roles[$0] != .system }
    }

    /// The newest leaf below a message, the message itself when it has no
    /// children. Turns saved later on another device extend the branch.
    func newestLeaf(under id: String) -> String {
        var headID = id
        var headOrder = -1
        var visited = Set<String>()
        var pending = [id]
        while let current = pending.popLast() {
            guard visited.insert(current).inserted else { continue }
            if let below = children[current], !below.isEmpty {
                pending.append(contentsOf: below)
            } else if let position = order[current], position > headOrder {
                headID = current
                headOrder = position
            }
        }
        return headID
    }

    /// The branch end to open a chat on: below the remembered one when it
    /// still exists, else below the newest stored row.
    func openingHead(remembered: String?) -> String? {
        if let remembered, contains(remembered) { return newestLeaf(under: remembered) }
        return ordered.last.map(newestLeaf(under:))
    }

    /// Ids from the root down to `head`.
    func path(to head: String?) -> [String] {
        var path: [String] = []
        var seen = Set<String>()
        var cursor = head
        while let id = cursor, contains(id), seen.insert(id).inserted {
            path.append(id)
            cursor = parentOf[id]
        }
        return path.reversed()
    }

    /// The conversation a chat opens on, without system rows.
    static func openingBranch(_ all: [ChatMessage], remembered: String?) -> [ChatMessage] {
        let tree = MessageTree(all)
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return tree.path(to: tree.openingHead(remembered: remembered)).compactMap { byID[$0] }.filter { $0.role != .system }
    }

    static func storedOrder(_ lhs: ChatMessage, _ rhs: ChatMessage) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        let left = roleOrder(lhs.role), right = roleOrder(rhs.role)
        if left != right { return left < right }
        return lhs.id < rhs.id
    }

    private static func roleOrder(_ role: MessageRole) -> Int {
        switch role {
        case .system: return 0
        case .user: return 1
        case .assistant: return 2
        }
    }
}
