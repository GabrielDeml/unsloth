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

    var openChatIsCharacterChat: Bool {
        currentThreadID.map(characterChatIDs.contains) ?? false
    }

    /// Reads which chats have a cast. A server without characters has none;
    /// a failed read keeps what was known.
    func loadCharacterChats() async {
        let session = self.session
        let json: JSONValue
        do {
            json = try await api.send("GET", "/api/characters/chat-index", timeout: 20)
        } catch APIError.server(let status, _) where status == 404 || status == 405 {
            guard session == self.session else { return }
            characterChatIDs = []
            return
        } catch {
            return
        }
        guard session == self.session else { return }
        let ids = Self.characterChatIDs(in: json)
        if ids != characterChatIDs { characterChatIDs = ids }
    }

    /// The chats of `GET /api/characters/chat-index` whose cast is not
    /// empty; a chat whose characters were all deleted is an ordinary one,
    /// as in the web app.
    static func characterChatIDs(in json: JSONValue) -> Set<String> {
        Set((json["chats"].object ?? [:]).compactMap { id, cast in cast.array.isEmpty ? nil : id })
    }
}
