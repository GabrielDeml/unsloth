// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import UIKit
import UserNotifications

extension ToolCall {
    /// The sentence the approval card shows for the server's `sandbox_paths`:
    /// the host paths an allowed call may read or write inside the OS
    /// sandbox. `nil` when the frame carries none.
    static func sandboxNote(_ value: JSONValue) -> String? {
        func paths(_ key: String) -> [String]? {
            guard case .array(let items) = value[key] else { return nil }
            return items.compactMap { $0.string.flatMap { $0.isEmpty ? nil : $0 } }
        }
        let read = paths("read")
        let write = paths("write")
        guard read != nil || write != nil else { return nil }
        let grants = (read ?? []).map { "\($0) (read-only)" } + (write ?? []).map { "\($0) (writable)" }
        return grants.isEmpty
            ? "Stays in the OS sandbox. The paths it names stay hidden from it."
            : "Stays in the OS sandbox. It can see only: \(grants.joined(separator: ", "))."
    }

    /// Why the server asks before a computer-use call, from its
    /// `computer_use` risks and the apps not used in the chat yet. `nil`
    /// when the frame names none.
    static func computerUseNote(_ value: JSONValue) -> String? {
        let risks = value["risks"].stringArray.prefix(8)
        let apps = value["apps"].stringArray.prefix(8).map { "\($0) has not been used in this chat" }
        let reasons = Array(risks) + apps
        return reasons.isEmpty ? nil : "Asking first because: \(reasons.joined(separator: "; "))."
    }

    /// The app a computer-use call may always allow, as the web app offers
    /// it: only when the call asks about one new app and no risk.
    static func alwaysAllowableApp(_ value: JSONValue) -> String? {
        let apps = value["apps"].stringArray.prefix(8)
        return value["risks"].stringArray.isEmpty && apps.count == 1 ? apps.first : nil
    }

    static let computerUseDefaultNote =
        "Allowing lets the model use the mouse and keyboard on this computer in this chat."
}

extension ChatStore {
    /// Chats whose reply is held until the user allows or denies a tool call.
    var approvalWaitingThreadIDs: Set<String> {
        var ids = Set<String>()
        for (assistantID, waiting) in tools.waitingApprovals {
            guard let reply = replies[assistantID], !waiting.isSubset(of: decidedApprovals) else { continue }
            ids.insert(reply.threadID)
        }
        return ids
    }

    /// Notes the calls a followed reply is waiting on, and announces one that
    /// starts waiting while the app is not in front: a reply the server owns
    /// denies an unanswered call a few minutes after no device is following it.
    func noteWaitingApprovals(in message: ChatMessage) {
        var waiting = Set<String>()
        var fresh: ToolCall?
        for case .toolCall(let call) in message.parts {
            guard let approvalID = call.approvalID, call.result == nil,
                  !decidedApprovals.contains(approvalID) else { continue }
            waiting.insert(approvalID)
            if tools.seenApprovals.insert(approvalID).inserted { fresh = call }
        }
        let previous = tools.waitingApprovals[message.id] ?? []
        if waiting != previous {
            var all = tools.waitingApprovals.filter { replies[$0.key] != nil }
            all[message.id] = waiting.isEmpty ? nil : waiting
            tools.waitingApprovals = all
            // A prompt that is no longer waiting comes off the lock screen.
            let gone = previous.subtracting(waiting).map(Self.approvalNotificationID)
            if !gone.isEmpty { notifications.withdraw(gone) }
        }
        if let fresh { announceApproval(fresh, threadID: message.threadID) }
    }

    /// A reply that is no longer followed has nothing left to approve, so
    /// its prompts come off the lock screen.
    func withdrawApprovals(ofReply assistantID: String) {
        guard let waiting = tools.waitingApprovals.removeValue(forKey: assistantID) else { return }
        notifications.withdraw(waiting.map(Self.approvalNotificationID))
    }

    /// Uses the "reply finished" setting: both say a chat needs a look.
    private func announceApproval(_ call: ToolCall, threadID: String) {
        guard notifications.isEnabled, UIApplication.shared.applicationState != .active,
              let approvalID = call.approvalID else { return }
        let content = UNMutableNotificationContent()
        content.title = threads.first { $0.id == threadID }?.title ?? ChatThread.untitled
        content.subtitle = "Waiting for your approval"
        content.body = ToolSummary.approvalPrompt(for: call)
        content.sound = .default
        content.threadIdentifier = threadID
        content.userInfo = ["threadID": threadID]
        notifications.post(content, identifier: Self.approvalNotificationID(approvalID))
    }

    private static func approvalNotificationID(_ approvalID: String) -> String {
        "approval-\(approvalID)"
    }
}
