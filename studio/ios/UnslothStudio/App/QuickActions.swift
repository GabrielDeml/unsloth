// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Observation
import UIKit

/// The home-screen quick actions (long press on the app icon).
enum QuickAction: String {
    case newChat = "new-chat"
    case temporaryChat = "temporary-chat"

    static func install() {
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(
                type: newChat.rawValue, localizedTitle: "New chat", localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "square.and.pencil")
            ),
            UIApplicationShortcutItem(
                type: temporaryChat.rawValue, localizedTitle: "Temporary chat", localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "timer")
            ),
        ]
    }
}

/// A quick action waiting for the chat: it arrives through the app and scene
/// delegates, before the app model may exist or while nobody is signed in.
@MainActor
@Observable
final class QuickActionInbox {
    static let shared = QuickActionInbox()
    var pending: QuickAction?

    func receive(_ item: UIApplicationShortcutItem) {
        if let action = QuickAction(rawValue: item.type) { pending = action }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        QuickAction.install()
        // Picks up downloads that ran while the app was not.
        _ = OnDeviceLibrary.shared
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == OnDeviceLibrary.sessionID else { return completionHandler() }
        OnDeviceLibrary.shared.backgroundEventsDone = completionHandler
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        // A cold launch from a quick action delivers it here, not to the scene delegate.
        if let item = options.shortcutItem { QuickActionInbox.shared.receive(item) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = QuickActionSceneDelegate.self
        return configuration
    }
}

final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        QuickActionInbox.shared.receive(shortcutItem)
        completionHandler(QuickAction(rawValue: shortcutItem.type) != nil)
    }
}

extension AppModel {
    /// The chat screen is shown after a launch or a sign-in: a waiting quick
    /// action or link decides what it opens on, otherwise the chat left open
    /// last. Opened files then join that chat's composer.
    func enteredChat() {
        let quickAction = runQuickAction()
        if !runLink() && !quickAction { chat.reopenLastChat() }
        showComposer()
        Task { await refreshGreetingName() }
    }

    /// Runs a waiting quick action once the chat is on screen; until then it
    /// waits, so one tapped while signed out runs after the sign-in.
    @discardableResult
    func runQuickAction() -> Bool {
        guard phase == .ready, let action = QuickActionInbox.shared.pending else { return false }
        QuickActionInbox.shared.pending = nil
        switch action {
        case .newChat:
            chat.newChat()
        case .temporaryChat:
            Task { await chat.startTemporaryChat() }
        }
        return true
    }
}
