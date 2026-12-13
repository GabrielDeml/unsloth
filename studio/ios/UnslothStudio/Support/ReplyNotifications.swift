// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation
import UIKit
import UserNotifications

/// The "reply finished" notification, a per-device setting that is off until
/// the user turns it on.
///
/// The notification is local: there is no push service. It can only be
/// posted while iOS still lets the app run in the background, which is
/// about half a minute after the user leaves it. A reply that finishes after
/// iOS has suspended the app keeps going on the server and is on screen when
/// the app is opened again, but nothing can announce it.
@MainActor
@Observable
final class ReplyNotifications: NSObject, UNUserNotificationCenterDelegate {
    private static let enabledKey = "chat.notifyWhenReplyFinishes"

    private(set) var isEnabled: Bool
    /// Notifications for this app are turned off in the Settings app.
    private(set) var isBlocked = false
    /// Opens a chat when its notification is tapped.
    @ObservationIgnored var onOpenThread: ((String) -> Void)?

    override init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        super.init()
        // Set at launch, so a tap that opens the app is delivered here.
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks for permission when the setting is turned on, never before.
    func setEnabled(_ enabled: Bool) async {
        guard enabled else { return store(false) }
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        isBlocked = !granted
        store(granted)
    }

    /// Notices permission changed in the Settings app.
    func refreshPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        isBlocked = settings.authorizationStatus == .denied
    }

    func replyFinished(threadID: String, chatTitle: String, preview: String) {
        guard isEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = chatTitle
        content.body = String(preview.prefix(180))
        content.sound = .default
        content.threadIdentifier = threadID
        content.userInfo = ["threadID": threadID]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Takes this app's notifications off the lock screen and out of
    /// Notification Center: they quote the account's chats.
    func removeAll() {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    private func store(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let threadID = response.notification.request.content.userInfo["threadID"] as? String
        Task { @MainActor in
            if let threadID { self.onOpenThread?(threadID) }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
