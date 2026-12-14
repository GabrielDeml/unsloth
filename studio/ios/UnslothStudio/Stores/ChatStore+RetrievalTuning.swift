// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Retrieval tuning: search mode, passages per search and auto-retrieve.
/// As in the web app, a change goes to the open chat's settings, or, with
/// no chat open, to the account's, which new chats and chats that store
/// none use.
extension ChatStore {
    /// Account changes waiting out a short pause, so dragging a slider sends one write.
    private static var pendingAccountTuning: [String: JSONValue] = [:]
    private static var accountTuningWrite: Task<Void, Never>?

    /// What the open chat's searches run with, or a new chat's.
    var openChatRetrievalTuning: RetrievalTuning {
        RetrievalTuning().merging(accountChatDefaults.retrieval).merging(currentThread?.settings?.values)
    }

    /// Whether the open chat, or the new chat on screen, searches documents:
    /// it picked a source, or its project has documents.
    var retrievalRunsHere: Bool {
        if openChatRetrieval != .off { return true }
        _ = projectSourcesReads
        let project = currentThread.flatMap { projectID(ofThread: $0.id) } ?? newChatProject?.id
        return project.flatMap { settingsWrites.instructions.projects[$0]?.hasSources } ?? false
    }

    /// `key` is the web app's setting name, such as "ragMode".
    func setRetrievalTuning(_ key: String, to value: JSONValue) {
        if let thread = currentThread {
            guard thread.settings?.values[key] != value else { return }
            updateSettings([key: value], ofThread: thread.id)
            return
        }
        guard accountChatDefaults.retrieval[key] != value else { return }
        accountChatDefaults.retrieval[key] = value
        Self.pendingAccountTuning[key] = value
        Self.accountTuningWrite?.cancel()
        let session = self.session
        Self.accountTuningWrite = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await self?.saveAccountTuning(session: session)
        }
    }

    private func saveAccountTuning(session: UUID) async {
        let patch = Self.pendingAccountTuning
        Self.pendingAccountTuning = [:]
        guard session == self.session, !patch.isEmpty else { return }
        do {
            try await api.send("PUT", "/api/chat/settings", body: patch.mapValues(\.any), timeout: 20)
        } catch {
            guard session == self.session else { return }
            // A later change cancelled this write on its way: that change's write carries these too.
            if error is CancellationError {
                Self.pendingAccountTuning.merge(patch) { newer, _ in newer }
                return
            }
            report(error, prefix: "Couldn't save the retrieval settings. ")
            // Shows the saved values again.
            if let json = try? await api.send("GET", "/api/chat/settings", timeout: 20), session == self.session {
                accountChatDefaults = AccountChatDefaults(json: json["settings"])
                // Changes still waiting to be sent keep showing.
                accountChatDefaults.retrieval.merge(Self.pendingAccountTuning) { _, waiting in waiting }
            }
        }
    }
}
