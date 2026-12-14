// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Pinned chats, stored on the server as the account's `pinnedChatIds`
/// setting so pins follow the account between the web app and the phone.
struct PinState: Equatable {
    /// One pin or unpin the user asked for, applied over the server's list.
    struct Operation: Equatable {
        /// Sent with every attempt, so the server applies a retried write once.
        let id = UUID().uuidString.lowercased()
        let rowIDs: [String]
        let pinned: Bool

        /// The web app's rule: new pins go first, an unpin drops its ids.
        func apply(to ids: [String]) -> [String] {
            guard pinned else { return ids.filter { !rowIDs.contains($0) } }
            return rowIDs.filter { !ids.contains($0) } + ids
        }
    }

    /// The server's list as last read; `nil` while the account never set one.
    var confirmed: [String]?
    var pending: [Operation] = []
    var isWriting = false
    /// Bumped on sign-out or server change, so late answers are dropped.
    var session = 0

    /// What the list shows: the server's list with unsaved changes on top.
    var ids: [String] { pending.reduce(confirmed ?? []) { $1.apply(to: $0) } }
}

extension ChatStore {
    var pinnedIDs: [String] { pins.ids }

    func isPinned(_ thread: ChatThread) -> Bool {
        pins.ids.contains(thread.rowID)
    }

    /// The server pins only chats it has; one still being created waits.
    func canPin(_ thread: ChatThread) -> Bool {
        isPinned(thread) || !unsyncedThreadIDs.contains(thread.id)
    }

    /// Reads the server's list. Skipped while a change is being saved: its
    /// answer brings the newer list.
    func loadPins() async {
        guard pins.pending.isEmpty, !pins.isWriting else { return }
        let session = pins.session
        guard let json = try? await api.send("GET", "/api/chat/pins", timeout: 20),
              pins.session == session, pins.pending.isEmpty, !pins.isWriting else { return }
        // The key is left out while the account has never pinned anything.
        pins.confirmed = json["pinnedIds"].isNull ? nil : json["pinnedIds"].stringArray
    }

    func setPinned(_ thread: ChatThread, _ pinned: Bool) {
        setPinned([thread], pinned)
    }

    /// Pins or unpins several chats in one write.
    func setPinned(_ threads: [ChatThread], _ pinned: Bool) {
        let rowIDs = threads.filter { isPinned($0) != pinned && canPin($0) }.map(\.rowID)
        guard !rowIDs.isEmpty else { return }
        pins.pending.append(PinState.Operation(rowIDs: rowIDs, pinned: pinned))
        Haptics.tap()
        guard !pins.isWriting else { return }
        pins.isWriting = true
        Task { await savePins() }
    }

    func resetPins() {
        pins = PinState(session: pins.session + 1)
    }

    /// Saves queued changes one at a time with the server's compare-and-set,
    /// as the web app does: the write lands only if the list is still the one
    /// it was based on, and otherwise is applied again to the newer list.
    private func savePins() async {
        let session = pins.session
        var failed = false
        while pins.session == session, let operation = pins.pending.first {
            var saved = false
            var refused = false
            for _ in 0..<8 {
                let expected = pins.confirmed
                var body: [String: Any] = [
                    "expected": expected.map { ["pinnedChatIds": $0] } ?? [String: Any](),
                    "expectedAbsent": expected == nil ? ["pinnedChatIds"] : [String](),
                    "patch": ["pinnedChatIds": operation.apply(to: expected ?? [])],
                    "operationId": operation.id,
                ]
                if !operation.pinned { body["unpinnedChatIds"] = operation.rowIDs }
                let json: JSONValue
                do {
                    json = try await api.send("POST", "/api/chat/settings/compare-and-set", body: body, timeout: 20)
                } catch {
                    guard pins.session == session else { return }
                    report(error, prefix: "Couldn't update pinned chats. ")
                    break
                }
                guard pins.session == session else { return }
                let current = json["settings"]["pinnedChatIds"]
                pins.confirmed = current.isNull ? nil : current.stringArray
                if json["applied"].bool == true {
                    saved = true
                    break
                }
                // Not applied although the list did not change: the server
                // turned the change down, as it does for a chat it no longer has.
                if pins.confirmed == expected {
                    refused = true
                    break
                }
            }
            guard pins.session == session else { return }
            pins.pending.removeAll { $0.id == operation.id }
            if !saved {
                failed = true
                if banner == nil {
                    banner = refused
                        ? "Couldn't pin the chat. It may have been deleted on another device."
                        : "Pinned chats changed on another device. Try again."
                }
            }
        }
        guard pins.session == session else { return }
        pins.isWriting = false
        // A change that did not save is dropped; show the server's list again.
        if failed { await loadPins() }
    }
}
