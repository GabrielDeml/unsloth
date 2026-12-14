// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Chats made with the web app's characters. Their replies are written from
/// the character cards, persona and lorebook, which only the web app builds,
/// so the phone shows them but sends nothing into them.
extension ChatStore {
    func isCharacterChat(_ thread: ChatThread) -> Bool {
        characterChatIDs.contains(thread.id)
    }

    /// The index, or, before it is read or when it cannot be, the open
    /// chat's messages: replies and turns written in character carry a
    /// roleplay record, as the web app checks. A chat the index lists with
    /// no characters left is an ordinary one.
    var openChatIsCharacterChat: Bool {
        guard let id = currentThreadID else { return false }
        if characterChatIDs.contains(id) { return true }
        return !castlessChatIDs.contains(id) && messages.contains { $0.threadID == id && $0.roleplayKind != nil }
    }

    /// The character a reply is shown under. A chat whose characters were
    /// all deleted is an ordinary one, whose replies the web app shows as
    /// written.
    func speakerName(of message: ChatMessage) -> String? {
        castlessChatIDs.contains(message.threadID) ? nil : message.speakerName
    }

    /// Reads which chats have a cast, and which lost all their characters.
    /// A server without characters has none; a failed read keeps what was
    /// known.
    func loadCharacterChats() async {
        let session = self.session
        let json: JSONValue
        do {
            json = try await api.send("GET", "/api/characters/chat-index", timeout: 20)
        } catch APIError.server(let status, _) where status == 404 || status == 405 {
            guard session == self.session else { return }
            characterChatIDs = []
            castlessChatIDs = []
            return
        } catch {
            return
        }
        guard session == self.session else { return }
        let ids = Self.characterChatIDs(in: json)
        if ids != characterChatIDs { characterChatIDs = ids }
        let castless = Set((json["chats"].object ?? [:]).keys).subtracting(ids)
        if castless != castlessChatIDs { castlessChatIDs = castless }
    }

    /// The chats of `GET /api/characters/chat-index` whose cast is not
    /// empty; a chat whose characters were all deleted is an ordinary one,
    /// as in the web app.
    static func characterChatIDs(in json: JSONValue) -> Set<String> {
        Set((json["chats"].object ?? [:]).compactMap { id, cast in cast.array.isEmpty ? nil : id })
    }
}
