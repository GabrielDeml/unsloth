// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The web app's Computer use switch: the model may use the mouse and
/// keyboard of the computer Studio runs on, each action approved as the
/// server asks. Permissions, coordinates and apps are set in Full Studio.
extension ChatStore {
    /// The next message offers the `computer` tool, as the web app's
    /// `computerUseToolsForTurn`: switched on here, Studio ready for it, and
    /// a model that can use Studio's tools.
    var sendsComputerUse: Bool { tools.computerUseEnabled && tools.computerUseReady && canSearchWeb }

    /// Why the selected model can't use the computer, as the web app's
    /// switch says. The server decides for a provider's model.
    var computerUseProblem: String? {
        if !canSearchWeb { return "This model can't call tools, so it can't use the computer." }
        if cloudModel == nil, status?.isVision != true { return "This model can't see images, so it can't use the computer." }
        return nil
    }

    /// Reads whether Studio can use its computer. Quiet on failure, keeping
    /// what was read before: a server without computer use offers none.
    func refreshComputerUse() async {
        let session = self.session
        guard let json = try? await api.send("GET", "/api/computer-use/status", timeout: 20),
              session == self.session else { return }
        applyComputerUseStatus(json)
    }

    /// Switched off, every chat's go-ahead is withdrawn; switched back on,
    /// chats stopped from the computer may use it again. The switch keeps
    /// its new value even when the call fails, as in the web app.
    func setComputerUse(_ on: Bool) {
        guard on != tools.computerUseEnabled,
              !on || (tools.computerUseReady && computerUseProblem == nil) else { return }
        tools.computerUseEnabled = on
        let session = self.session
        Task {
            if on {
                guard let json = try? await api.send("POST", "/api/computer-use/resume", timeout: 20),
                      session == self.session else { return }
                applyComputerUseStatus(json)
            } else {
                _ = try? await api.send("POST", "/api/computer-use/revoke", timeout: 20)
            }
        }
    }

    private func applyComputerUseStatus(_ json: JSONValue) {
        let available = json["available"].bool == true
        let ready = available && json["enabled"].bool == true
        if tools.computerUseAvailable != available { tools.computerUseAvailable = available }
        if tools.computerUseReady != ready { tools.computerUseReady = ready }
    }
}
