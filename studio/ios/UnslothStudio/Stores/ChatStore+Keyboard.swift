// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The web app's "send with" preference (`chat.sendShortcut` in the account's
/// client preferences), applied to Return on a hardware keyboard.
enum SendShortcut: String {
    /// Return sends; Shift-Return starts a new line.
    case enter
    /// Return sends until the draft has a line break, then Command-Return does.
    case modEnterMultiline = "mod-enter-multiline"
    /// Command-Return sends; Return starts a new line.
    case modEnter = "mod-enter"

    /// Whether Return with these modifiers sends `draft` (true) or is left to
    /// the text field as a new line (false). Mirrors the web composer, where
    /// Control counts as Command and Option always types a line break.
    func sends(modifiers: EventModifiers, draft: String) -> Bool {
        if modifiers.contains(.option) { return false }
        if modifiers.contains(.command), modifiers.contains(.control) { return false }
        let withCommand = modifiers.contains(.command) || modifiers.contains(.control)
        let commandOnly = self == .modEnter || (self == .modEnterMultiline && draft.contains("\n"))
        if commandOnly { return withCommand }
        return !modifiers.contains(.shift)
    }
}

extension ChatStore {
    /// Reads the account's send key preference. Best effort: on failure the
    /// current choice stays.
    func refreshSendShortcut() async {
        guard let json = try? await api.send("GET", "/api/settings/client-preferences", timeout: 20) else { return }
        sendShortcut = json["chat"]["sendShortcut"].string.flatMap(SendShortcut.init(rawValue:)) ?? .enter
    }

    /// The tool call of the running reply that waits for the user to allow
    /// or deny it, if any.
    var pendingApproval: ToolCall? {
        guard isGenerating, let last = messages.last, last.role == .assistant else { return nil }
        for case .toolCall(let call) in last.parts {
            if let approvalID = call.approvalID, call.result == nil, !decidedApprovals.contains(approvalID) {
                return call
            }
        }
        return nil
    }
}
