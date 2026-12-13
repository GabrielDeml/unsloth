// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Python and terminal calls the server moved to the background: what they
/// are doing now, and stopping them.
extension ChatStore {
    /// Looks a chat's background task up by the label its call's result
    /// names. Nil when the answer did not come (try again later). A server
    /// without the endpoint answers `.unsupported`, never an error.
    func backgroundTask(threadID: String, label: String) async -> BackgroundTaskLookup? {
        let query = [
            URLQueryItem(name: "thread_id", value: threadID),
            URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "lines", value: String(BackgroundTask.tailLines)),
        ]
        do {
            let json = try await api.send("GET", "/api/inference/tool-tasks/by-label", query: query, timeout: 20)
            return .ready(BackgroundTask(json: json))
        } catch APIError.server(let status, let message) where status == 404 || status == 405 {
            // The route's own 404 names the task; any other 404 is a server
            // that predates the endpoint.
            return status == 404 && message == Self.noSuchTask ? .gone : .unsupported
        } catch {
            return nil
        }
    }

    /// Stops a background task. A task the server no longer tracks has
    /// stopped already, so that is not an error.
    func stopBackgroundTask(id: String) async throws {
        do {
            try await api.send("POST", "/api/inference/tool-tasks/\(Self.pathComponent(id))/stop", timeout: 20)
        } catch APIError.server(let status, _) where status == 404 {
            return
        }
    }

    private static let noSuchTask = "No such background task"
}
