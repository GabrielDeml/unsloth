// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

@main
struct UnslothStudioApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .tint(Theme.primary)
        }
        .commands { ChatCommands() }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            switch app.phase {
            case .launching:
                LaunchView()
            case .unreachable:
                ServerUnreachableView()
                    .transition(.opacity)
            case .setup:
                ServerSetupView()
                    .transition(.opacity)
            case .login:
                LoginView()
                    .transition(.opacity)
            case .changePassword:
                ChangePasswordView()
                    .transition(.opacity)
            case .ready:
                ChatScreen()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: app.phase)
        .task {
            app.chat.settings.appearance.apply()
            await app.bootstrap()
        }
        .sheet(isPresented: cloudflarePresented) {
            if let server = app.cloudflareChallenge {
                CloudflareAccessSheet(server: server) { success in
                    app.cloudflareFinished(success: success)
                }
            }
        }
        .onChange(of: QuickActionInbox.shared.pending) {
            app.runQuickAction()
        }
        .onOpenURL { app.handleOpenURL($0) }
        .task(id: app.phase == .ready && scenePhase == .active) {
            // Other devices' changes are followed only while the app is in front.
            guard app.phase == .ready, scenePhase == .active else { return }
            await app.chat.followRemoteChanges()
        }
        .onChange(of: scenePhase) { old, phase in
            if phase != .active { app.chat.drafts.flush() }
            // Leaving the foreground, not the steps on the way back to it.
            if old == .active { app.chat.liveSaveRequests += 1 }
            guard phase == .active else { return }
            app.chat.notifications.appBecameActive()
            // A window opened later (iPad) picks up the chosen appearance too.
            app.chat.settings.appearance.apply()
            if app.phase == .unreachable { Task { await app.retryConnection() } }
            if app.phase == .login || app.phase == .changePassword { Task { await app.refreshSignInStatus() } }
            guard app.phase == .ready else { return }
            Task { await app.chat.refreshOnForeground() }
            Task { await app.refreshGreetingName() }
        }
    }

    private var cloudflarePresented: Binding<Bool> {
        Binding(
            get: { app.cloudflareChallenge != nil },
            set: { presented in
                if !presented, app.cloudflareChallenge != nil {
                    app.cloudflareFinished(success: false)
                }
            }
        )
    }
}

private struct LaunchView: View {
    var body: some View {
        VStack(spacing: 18) {
            Image("Logo")
                .resizable()
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityHidden(true)
            ProgressView()
        }
    }
}
