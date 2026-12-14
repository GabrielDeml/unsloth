// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Off, where the model can turn thinking off, then its levels: picking a
/// level turns thinking on at it, as the web app's Effort slider does.
struct ThinkingPicker: View {
    let chat: ChatStore

    /// Not a level any model has (the web app's `OFF_LEVEL`).
    private static let off = "off"

    var body: some View {
        if let controls = chat.reasoningControls, let choice = chat.openChatThinking {
            Picker("Thinking", selection: Binding(
                get: { choice.on ? choice.effort ?? Self.off : Self.off },
                set: { chat.chooseThinking($0 == Self.off ? nil : $0) }
            )) {
                if controls.showsToggle {
                    Text("Off").tag(Self.off)
                }
                ForEach(controls.levels, id: \.self) { level in
                    Text(Self.label(level, chat: chat)).tag(level)
                }
            }
        }
    }

    /// What the control reads for this choice.
    static func label(_ choice: ThinkingChoice, chat: ChatStore) -> String {
        guard choice.on, let effort = choice.effort else { return "Off" }
        return label(effort, chat: chat)
    }

    /// The web app's `effortLabel`.
    static func label(_ level: String, chat: ChatStore) -> String {
        guard level == "xhigh" else { return level.prefix(1).uppercased() + level.dropFirst() }
        let model = chat.cloudModel?.modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return model.hasPrefix("claude-opus-4-6") || model.hasPrefix("claude-sonnet-4-6") ? "Max" : "Extra High"
    }
}
