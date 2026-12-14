// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Whole-chat actions from the chat list and the open chat: fork, regenerate
/// the title, share as Markdown, and keeping the list in step with other
/// devices.
extension ChatStore {
    // MARK: Account chat settings

    /// Reads the account's chat settings the web app keeps on the server.
    /// Only the auto-title choice matters here; it is off unless turned on.
    func refreshChatSettings() async {
        Task { await refreshAccountExtras() }
        Task { await refreshToolCallsPaused() }
        let session = pins.session
        guard let json = try? await api.send("GET", "/api/chat/settings", timeout: 20),
              pins.session == session else { return }
        autoTitle = json["settings"]["autoTitle"].bool ?? false
        accountChatDefaults = AccountChatDefaults(json: json["settings"])
        tools.accountPermissionMode = ToolPermissionMode(accountSettings: json["settings"])
        adoptAccountSettings(json["settings"])
    }

    // MARK: Fork

    /// Compare chats are not forked, as in the web app, and a chat can only be
    /// forked once its messages are on the server.
    func canFork(_ thread: ChatThread) -> Bool {
        thread.pairID == nil && !unsyncedThreadIDs.contains(thread.id)
            && !(isWritingOpenChat && thread.id == currentThreadID)
    }

    /// The open chat, when `message` can end a fork of it: a finished
    /// message of that chat that is saved on the server.
    func forkableThread(at message: ChatMessage) -> ChatThread? {
        guard let thread = currentThread, thread.pairID == nil, message.threadID == thread.id,
              !message.isStreaming, !(message.role == .assistant && message.isEmpty),
              !unsavedReplyIDs.contains(message.id) else { return nil }
        return thread
    }

    /// Copies the chat into a new one on the server, which names it
    /// "Title (1)", and opens the copy. The copy ends at `message` when one
    /// is given; else the open chat is copied up to the branch on screen,
    /// and another chat up to its latest message.
    func fork(_ thread: ChatThread, from message: ChatMessage? = nil) async {
        guard canFork(thread) else { return }
        let session = pins.session
        var body: [String: Any] = [
            "newThreadId": UUID().uuidString.lowercased(),
            "createdAt": Date().milliseconds,
        ]
        if let message {
            body["messageId"] = message.id
        } else if thread.id == currentThreadID,
           let tip = messages.last(where: { !$0.isStreaming && !($0.role == .assistant && $0.isEmpty) }) {
            body["messageId"] = tip.id
        }
        do {
            let json = try await api.send(
                "POST", "/api/chat/threads/\(Self.pathComponent(thread.id))/fork", body: body, timeout: 60
            )
            guard let forked = ChatThread(json: json["thread"]) else { throw APIError.invalidResponse }
            guard pins.session == session else { return }
            threads.removeAll { $0.id == forked.id }
            threads.insert(forked, at: 0)
            // The copy keeps the original's characters until the list of
            // character chats is read again.
            if characterChatIDs.contains(thread.id) { characterChatIDs.insert(forked.id) }
            if castlessChatIDs.contains(thread.id) { castlessChatIDs.insert(forked.id) }
            Haptics.success()
            // A reply started meanwhile keeps the screen; the copy waits in the list.
            if !isGenerating { open(forked) }
            if let warning = json["containerSnapshotWarning"].string, !warning.isEmpty {
                banner = warning
            }
        } catch {
            guard pins.session == session else { return }
            report(error, prefix: "Couldn't fork the chat. ")
        }
    }

    // MARK: Title

    /// Writes a new title from the latest messages. Only the model that
    /// answered the chat, or the model on the server, is asked, so messages
    /// never reach a provider they were not sent to. Without one, the first
    /// question is the title, as for a chat that is not auto-titled.
    func regenerateTitle(_ thread: ChatThread) async {
        let session = pins.session
        let startTitle = threads.first { $0.id == thread.id }?.title ?? thread.title
        let branch: [ChatMessage]
        do {
            branch = try await savedBranch(of: thread)
        } catch {
            report(error, prefix: "Couldn't regenerate the title. ")
            return
        }
        let excerpt = Self.titleExcerpt(branch)
        guard !excerpt.isEmpty else {
            banner = "This chat has no messages to title yet."
            return
        }

        await refreshStatus()
        let title: String
        if let request = titleRequest(for: thread, excerpt: excerpt, prompt: Self.titleRefreshPrompt) {
            let answer = await withTaskGroup(of: String?.self) { group -> String? in
                group.addTask { await self.titleText(payload: request.payload, streamed: request.streamed) }
                group.addTask {
                    try? await Task.sleep(for: .seconds(30))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard let answer, let normalized = Self.normalizeTitle(answer) else {
                if pins.session == session { banner = "The model didn't return a title. Try again." }
                return
            }
            title = normalized
        } else {
            let question = branch.first { $0.role == .user }?.text ?? ""
            title = Self.provisionalTitle(from: question)
        }

        guard pins.session == session, title != startTitle,
              let index = threads.firstIndex(where: { $0.id == thread.id }),
              // A rename made meanwhile wins.
              threads[index].title == startTitle else { return }
        do {
            try await api.send(
                "PATCH", "/api/chat/threads/\(Self.pathComponent(thread.id))",
                body: ["title": title, "expectedTitle": startTitle, "preserveTitleModifiedAt": true]
            )
            guard let index = threads.firstIndex(where: { $0.id == thread.id }),
                  threads[index].title == startTitle else { return }
            threads[index].title = title
            Haptics.success()
        } catch APIError.server(409, _) {
            // Renamed elsewhere while the title was written; that name stays.
        } catch {
            report(error, prefix: "Couldn't save the title. ")
        }
    }

    struct TitleRequest {
        var payload: [String: Any]
        var streamed: Bool
    }

    /// The request that titles a chat from `excerpt`, written by the model
    /// that answered the chat, else by the model on the server.
    func titleRequest(for thread: ChatThread, excerpt: String, prompt: String) -> TitleRequest? {
        var payload: [String: Any] = [
            "stream": false,
            "temperature": 0.2,
            "max_tokens": 24,
            "enable_tools": false,
            "messages": [
                ["role": "system", "content": prompt],
                ["role": "user", "content": excerpt],
            ],
        ]
        // A chat on this device's model is titled there, whatever is chosen now.
        if let titler = cloudModel?.id == thread.modelID ? cloudModel : OnDeviceModels.availableModel(id: thread.modelID) {
            payload["model"] = titler.modelID
            payload.merge(titler.routingFields) { _, new in new }
            // Reasoning models spend a small budget on thinking alone.
            payload["max_tokens"] = 64
            if titler.reasoning?.canTurnOff == true { payload["reasoning_effort"] = "none" }
            return TitleRequest(payload: payload, streamed: true)
        }
        guard let status, status.hasModel, let model = status.activeModel else { return nil }
        payload["model"] = chosenLoadedCheckpoint ?? model
        payload["top_p"] = 0.9
        payload["top_k"] = 20
        payload["repetition_penalty"] = 1.0
        payload["enable_thinking"] = false
        payload["reasoning_effort"] = "none"
        return TitleRequest(payload: payload, streamed: false)
    }

    private static let titleRefreshPrompt =
        "Write 1 concise chat title for what this conversation is about now. The excerpt holds its latest "
        + "messages, oldest first; weight the newest most. Rules: 2-6 words, no quotes, no punctuation, "
        + "do not echo input. Write the title in the same language as the conversation. Output title only."

    /// The web app's excerpt: the latest turns, newest first until about 900
    /// characters, then put back in order.
    static func titleExcerpt(_ messages: [ChatMessage]) -> String {
        var lines: [String] = []
        var used = 0
        for message in messages.reversed() where message.role != .system {
            let text = message.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty else { continue }
            let label = message.role == .user ? "User: " : "Assistant: "
            let room = min(300, 900 - used - label.count)
            if room < 40 { break }
            let line = label + String(text.prefix(room)).trimmingCharacters(in: .whitespaces)
            lines.append(line)
            used += line.count + 1
        }
        return lines.reversed().joined(separator: "\n")
    }

    // MARK: Share

    /// The chat as Markdown, for the share sheet.
    func markdown(for thread: ChatThread) async throws -> String {
        do {
            let title = threads.first { $0.id == thread.id }?.title ?? thread.title
            return ChatMarkdown.render(title: title, messages: try await savedBranch(of: thread))
        } catch {
            report(error, prefix: "Couldn't share the chat. ")
            throw error
        }
    }

    /// The branch on screen for the open chat, else the one opening it shows.
    private func savedBranch(of thread: ChatThread) async throws -> [ChatMessage] {
        if thread.id == currentThreadID, !messages.isEmpty {
            return messages.filter { !$0.isStreaming }
        }
        let json = try await api.send("GET", "/api/chat/threads/\(Self.pathComponent(thread.id))/messages")
        let all = json["messages"].array.compactMap(ChatMessage.init(json:))
        return MessageTree.openingBranch(all, remembered: branchHeads.head(for: thread.id))
    }

    // MARK: Live sync

    /// Whether a reply followed or being saved here belongs to the open chat.
    private var isWritingOpenChat: Bool {
        guard let currentThreadID else { return false }
        return replies.values.contains { $0.threadID == currentThreadID }
            || settlingReplies.values.contains { $0.threadID == currentThreadID }
    }

    /// Polls the server's change counters while the app is in front, as the
    /// web app does, so chats changed on another device show up here: the
    /// list is read again when anything changed, and the open chat when it
    /// changed and nothing is running here. The model status is read again
    /// too, as the web app's loaded-models card does, so a model loaded or
    /// unloaded on another device shows here. Returns when cancelled.
    func followRemoteChanges() async {
        var historyRevision: Int?
        var openRevision: (threadID: String, revision: Int, replyChanges: Int)?
        var hasCounters = true
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            // A load started here reads the status itself when it ends.
            if loadProgress == nil { await refreshStatus(quietly: true) }
            guard hasCounters, !Task.isCancelled else { continue }
            // A reply here writes to the chat while it runs; what it wrote is
            // already on screen, so it is not read back.
            if isWritingOpenChat { continue }
            let open = currentThreadID.flatMap { unsyncedThreadIDs.contains($0) ? nil : $0 }
            let json: JSONValue
            do {
                json = try await api.send(
                    "GET", "/api/chat/revision",
                    query: open.map { [URLQueryItem(name: "threadId", value: $0)] } ?? [],
                    timeout: 15
                )
            } catch APIError.server(let status, _) where status == 404 || status == 405 {
                hasCounters = false
                continue
            } catch {
                continue
            }
            guard !Task.isCancelled, let revision = json["revision"].int else { continue }
            // The server can be reached again: saves that failed are made now.
            if !unsavedMessages.isEmpty { await saveUnsavedMessages() }
            if let historyRevision, historyRevision != revision {
                await refreshThreads()
            }
            historyRevision = revision

            guard let open, open == currentThreadID, let threadRevision = json["threads"][open].int else {
                openRevision = nil
                continue
            }
            // A reply that started or ended here since the last look made
            // the change itself.
            let changes = replyChanges[open, default: 0]
            if let seen = openRevision, seen.threadID == open, seen.revision != threadRevision,
               seen.replyChanges == changes {
                // Waits while something runs here; the change is read later.
                guard !isWritingOpenChat, !isLoadingMessages else { continue }
                await reloadMessages(for: open, showSpinner: false)
            }
            openRevision = (open, threadRevision, changes)
        }
    }
}

// MARK: - Markdown export

/// A chat for the share sheet, rendered only when a target asks for it.
struct ChatShareItem: Transferable {
    let render: @Sendable () async throws -> String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { item in
            Data(try await item.render().utf8)
        }
    }
}

enum ChatMarkdown {
    /// Reasoning longer than this is left out of a shared chat.
    private static let reasoningLimit = 600

    /// The title, then each turn under a speaker heading, as the web app's
    /// Markdown export. Tool activity is left out; attachments are named.
    static func render(title: String, messages: [ChatMessage]) -> String {
        var sections = ["# \(title)"]
        for message in messages where message.role != .system {
            var blocks: [String] = []
            let reasoning = message.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.role == .assistant, !reasoning.isEmpty, reasoning.count <= reasoningLimit {
                let quoted = reasoning.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.isEmpty ? ">" : "> \($0)" }
                    .joined(separator: "\n")
                blocks.append("> **Thinking**\n>\n\(quoted)")
            }
            // A spoken reply's audio is left out, as the web app's export does.
            let text = AudioPlayerTag.removing(from: message.text, placeholder: "[generated audio omitted]")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(text) }
            var attached = message.attachments.map(\.name)
            for part in message.parts {
                switch part {
                case .image: attached.append("Image")
                case .file(let name): attached.append(name)
                default: break
                }
            }
            if !attached.isEmpty {
                blocks.append("*Attached: \(attached.joined(separator: ", "))*")
            }
            guard !blocks.isEmpty else { continue }
            let speaker = message.role == .user ? "User" : "Assistant"
            sections.append("## \(speaker)\n\n" + blocks.joined(separator: "\n\n"))
        }
        return sections.joined(separator: "\n\n") + "\n"
    }
}
