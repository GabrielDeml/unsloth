// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// What a rewind put back, or would put back on a dry run, as the server
/// reports it (POST /api/chat/threads/{id}/rewind).
struct FileRewind {
    /// The user messages rewound: the chosen one and every later one on the branch.
    var turnIDs: [String]
    var restored: [String]
    var deleted: [String]
    var recreated: [String]
    /// Files changed since, which are left as they are.
    var conflicts: [String]
    /// Files the history could not keep, which cannot be put back.
    var untracked: [String]
    var errors: [String]
    /// Names the files this rewind put back, so a second rewind can undo it.
    /// Absent on a dry run, when nothing changed, and on older servers.
    var undoTurnID: String?

    init(turnIDs: [String], json: JSONValue) {
        self.turnIDs = turnIDs
        func paths(_ key: String) -> [String] { json[key].array.compactMap(\.string) }
        restored = paths("restored")
        deleted = paths("deleted")
        recreated = paths("recreated")
        conflicts = paths("conflicts")
        untracked = paths("untracked")
        errors = paths("errors")
        undoTurnID = json["undo_turn_id"].string
    }

    var changedCount: Int { restored.count + deleted.count + recreated.count }
    var skippedCount: Int { conflicts.count + untracked.count }

    /// What the confirmation says, in the web app's words.
    var summary: String {
        var lines = ["Files to restore: \(restored.count). To remove: \(deleted.count). To recreate: \(recreated.count)."]
        func list(_ label: String, _ files: [String]) {
            guard !files.isEmpty else { return }
            let more = files.count > 5 ? ", and \(files.count - 5) more" : ""
            lines.append("\(label): \(files.prefix(5).joined(separator: ", "))\(more)")
        }
        list("Changed since, will be skipped", conflicts)
        list("Cannot be restored", untracked)
        lines.append("Files include code. Programs, packages and files outside this chat's folder are not changed.")
        return lines.joined(separator: "\n\n")
    }
}

/// A rewind the notice offers to undo, in the chat it was made in.
struct RewindUndo {
    var threadID: String
    var turnID: String
    /// The notice that offers it.
    var notice: String
}

/// "Rewind files to here" on a question: puts back the files the chat's
/// tools changed from that turn on. Only files: the conversation stays.
extension ChatStore {
    /// Whether `message` offers a rewind: a question in the open chat, once
    /// the chat is on the server and not an archived one being read.
    func canRewindFiles(to message: ChatMessage) -> Bool {
        guard !rewindUnsupported, message.role == .user, let threadID = currentThreadID,
              message.threadID == threadID, !openChatIsArchived else { return false }
        return !unsyncedThreadIDs.contains(threadID)
    }

    /// Asks the server what a rewind to `message` would change, without
    /// changing anything. Nil when there is nothing to confirm; the banner
    /// then says why.
    func previewRewind(to message: ChatMessage) async -> FileRewind? {
        guard let start = messages.firstIndex(where: { $0.id == message.id }) else { return nil }
        let turnIDs = messages[start...].filter { $0.role == .user }.map(\.id)
        let session = self.session
        // The answer is shown only in the chat it was asked from.
        func stillOpen() -> Bool { session == self.session && currentThreadID == message.threadID }
        do {
            let preview = try await rewind(threadID: message.threadID, turnIDs: turnIDs, dryRun: true)
            guard stillOpen() else { return nil }
            if preview.changedCount > 0 { return preview }
            if preview.skippedCount > 0 {
                banner = preview.skippedCount == 1
                    ? "1 changed file can't be restored and stays as it is."
                    : "\(preview.skippedCount) changed files can't be restored and stay as they are."
            } else {
                noticeText = "No files changed after this message."
                banner = noticeText
            }
            return nil
        } catch APIError.server(let status, let detail) where status == 405 || (status == 404 && !detail.hasPrefix("Thread ")) {
            guard session == self.session else { return nil }
            // The route's own 404 names the chat; any other is a server
            // that predates Rewind.
            rewindUnsupported = true
            guard stillOpen() else { return nil }
            banner = "This server can't rewind files. Update Unsloth Studio to use Rewind."
            return nil
        } catch {
            guard stillOpen() else { return nil }
            report(error, prefix: "Couldn't check the file changes. ")
            return nil
        }
    }

    /// Puts the files back, then says on the banner what was done.
    func rewindFiles(_ preview: FileRewind, threadID: String) async {
        let session = self.session
        do {
            let result = try await rewind(threadID: threadID, turnIDs: preview.turnIDs, dryRun: false)
            guard session == self.session else { return }
            let changed = result.changedCount
            let skipped = result.skippedCount + result.errors.count
            if changed == 0, skipped > 0 {
                banner = "Couldn't restore files. \(skipped) skipped."
                return
            }
            var notice = switch changed {
            case 0: "No files needed restoring."
            case 1: "Restored 1 file."
            default: "Restored \(changed) files."
            }
            if skipped > 0 { notice += " \(skipped) skipped." }
            Haptics.success()
            rewindUndo = result.undoTurnID.flatMap { turnID in
                currentThreadID == threadID ? RewindUndo(threadID: threadID, turnID: turnID, notice: notice) : nil
            }
            noticeText = notice
            banner = notice
        } catch {
            guard session == self.session else { return }
            report(error, prefix: "Couldn't restore files. ")
        }
    }

    /// The undo `banner` offers, if it is the open chat's rewind notice.
    func rewindUndo(offeredBy banner: String) -> RewindUndo? {
        guard let rewindUndo, rewindUndo.notice == banner, rewindUndo.threadID == currentThreadID else { return nil }
        return rewindUndo
    }

    /// Puts the files back as they were before the last rewind: the server
    /// rewinds the turn that rewind recorded, as the web app's Undo does.
    func undoRewind() async {
        guard let undo = rewindUndo, undo.threadID == currentThreadID else { return }
        guard !replyingThreadIDs.contains(undo.threadID) else {
            banner = "Wait for the current response to finish."
            return
        }
        rewindUndo = nil
        let session = self.session
        do {
            let result = try await rewind(threadID: undo.threadID, turnIDs: [undo.turnID], dryRun: false)
            guard session == self.session else { return }
            let skipped = result.skippedCount + result.errors.count
            var notice = result.changedCount == 0 ? "Couldn't undo the file restore." : "File restore undone."
            if skipped > 0 { notice += " \(skipped) skipped." }
            if result.changedCount > 0 {
                Haptics.success()
                noticeText = notice
            }
            banner = notice
        } catch APIError.server(let status, let detail) where status == 405 || (status == 404 && !detail.hasPrefix("Thread ")) {
            guard session == self.session else { return }
            banner = "This server can't undo a file rewind."
        } catch {
            guard session == self.session else { return }
            report(error, prefix: "Couldn't undo the file restore. ")
        }
    }

    private func rewind(threadID: String, turnIDs: [String], dryRun: Bool) async throws -> FileRewind {
        let json = try await api.send(
            "POST", "/api/chat/threads/\(Self.pathComponent(threadID))/rewind",
            body: ["turn_ids": turnIDs, "dry_run": dryRun], timeout: 60
        )
        return FileRewind(turnIDs: turnIDs, json: json)
    }
}
