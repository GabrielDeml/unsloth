// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

extension AppModel {
    /// Changes the signed-in account's password from Settings. The server
    /// signs out every other session of the account and answers with a new
    /// one for this device, which the API client keeps. The session parked
    /// for Full Studio is one of those signed out, so it is opened again with
    /// the new password, as after the forced change.
    func changePasswordFromSettings(current: String, new: String) async throws {
        do {
            try await api.changePassword(current: current, new: new)
        } catch let error as APIError {
            switch error {
            case .sessionExpired, .cloudflareAccessRequired, .passwordChangeRequired:
                chat.onFatalError?(error)
            default:
                break
            }
            throw error
        }
        await restartWebSession(password: new)
    }

    /// Opens Full Studio's session again after a password change, under the
    /// account's own name: after a relaunch the sign-in that named it is
    /// gone, and a multi-user server needs the right one.
    func restartWebSession(password: String) async {
        let account = try? await api.send("GET", "/api/auth/account", timeout: 20)
        let username = account?["username"].string ?? sessionUsername ?? defaultUsername
        await startWebSession(username: username, password: password)
    }
}
