// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// An unsloth://chat link, read as the web app reads its /chat links
/// (`chat-search.ts`): a query wins over a chat, a chat over a project.
/// The app's own `model` (the Lock Screen widget's) comes after those, and
/// a link with none of them is a new chat.
enum ChatLink: Equatable {
    case thread(String)
    case project(String)
    /// A new chat with this text in the composer, never sent on its own.
    case newChat(String)
    /// A new chat with the model a chat names by this id (see SharedChatModel).
    case model(String)
    case blankChat

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "unsloth",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ((components.host ?? "") + components.path).trimmingCharacters(in: ["/"]) == "chat" else { return nil }
        // As URLSearchParams reads them, so a "+" is a space.
        func value(_ name: String) -> String? {
            components.percentEncodedQueryItems?.first { $0.name == name }?.value?
                .replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        if let text = value("q"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self = .newChat(text)
        } else if let id = value("thread"), !id.isEmpty {
            self = .thread(id)
        } else if let id = value("project"), !id.isEmpty {
            self = .project(id)
        } else if let id = value("model"), !id.isEmpty {
            self = .model(id)
        } else {
            self = .blankChat
        }
    }
}

extension AppModel {
    /// A link or a file handed to the app ("Open in Unsloth"). Either waits
    /// until the chat is on screen, so one that arrives signed out is used
    /// after the sign-in.
    func handleOpenURL(_ url: URL) {
        if url.isFileURL {
            openedFiles.append(Self.takeOpenedFile(url))
            if phase == .ready { showComposer() }
        } else if let link = ChatLink(url) {
            pendingLink = link
            runLink()
        }
    }

    /// Opens what a waiting link asks for. Returns whether it changed the chat.
    /// The lists are read before the chat is shown, so a chat or project this
    /// account doesn't have leaves the screen as it is and says so.
    @discardableResult
    func runLink() -> Bool {
        guard phase == .ready, let link = pendingLink else { return false }
        pendingLink = nil
        switch link {
        case .thread(let id):
            guard chat.listedThreads.contains(where: { $0.id == id }) else {
                chat.banner = "Couldn't find the chat that link points to."
                return false
            }
            chat.openThread(id: id)
        case .project(let id):
            guard chat.project(id: id) != nil else {
                chat.banner = "Couldn't find the project that link points to."
                return false
            }
            chat.newChat(inProject: id)
        case .newChat(let text):
            chat.newChat()
            // A new chat has one draft here, so text already in it is kept.
            let draft = chat.drafts.text(for: nil)
            let kept = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            chat.drafts.set(kept ? text : draft + "\n\n" + text, for: nil)
            composerDraftReloads += 1
        case .model(let id):
            guard let choice = chat.modelChoice(id: id) else {
                chat.banner = "Couldn't find the model that link points to."
                return false
            }
            chat.newChat()
            Task {
                // A load in progress or a choice of quantization is shown in the list.
                if await !chat.choose(choice) { modelListRequests += 1 }
            }
        case .blankChat:
            chat.newChat()
        }
        return true
    }

    /// Opened files go to the composer of the chat on screen; a chat that
    /// has none (archived, or with a character) gives way to a new chat.
    func showComposer() {
        guard phase == .ready, !openedFiles.isEmpty,
              chat.openChatIsArchived || chat.openChatIsCharacterChat else { return }
        chat.newChat()
    }

    /// The system's copy of an opened file is in Documents/Inbox, which
    /// nothing empties; it is moved to the temporary folder instead.
    private static func takeOpenedFile(_ url: URL) -> URL {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              url.resolvingSymlinksInPath().path.hasPrefix(
                  documents.appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath().path + "/"
              ) else { return url }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Opened", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let moved = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: moved)
            return moved
        } catch {
            return url
        }
    }
}
