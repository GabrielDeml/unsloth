// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Shown in a reply's action row while it is read aloud: a moving speaker
/// that says so, and stops the reading when tapped. Paused from the lock
/// screen, it stands still and continues the reading when tapped.
struct StopReadingButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let paused = ReplySpeaker.shared.isPaused
        Button {
            if paused { ReplySpeaker.shared.resume() } else { ReplySpeaker.shared.stop() }
        } label: {
            Image(systemName: paused ? "speaker.fill" : "speaker.wave.2.fill")
                .font(.system(size: 14, weight: .medium))
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion && !paused)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Laid out as 34 by 34, like the reply's other actions.
        .padding(.horizontal, -1)
        .padding(.vertical, -5)
        .foregroundStyle(Theme.link)
        .accessibilityLabel(paused ? "Continue reading" : "Stop reading")
    }
}

/// The Read aloud or Stop reading item of a reply's menu.
struct ReadAloudMenuItem: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage

    var body: some View {
        if ReplySpeaker.shared.isReading(message) {
            if ReplySpeaker.shared.isPaused {
                Button {
                    ReplySpeaker.shared.resume()
                } label: {
                    Label("Continue reading", systemImage: "speaker.wave.2")
                }
            }
            Button {
                ReplySpeaker.shared.stop()
            } label: {
                Label("Stop reading", systemImage: "speaker.slash")
            }
        } else {
            Button {
                ReplySpeaker.shared.read(message, in: app.chat)
            } label: {
                Label("Read aloud", systemImage: "speaker.wave.2")
            }
        }
    }
}

/// "Fork from here" in a message's menu: a new chat that ends at this
/// message. Shown for messages saved on the server, and unavailable while
/// the chat is writing a reply.
struct ForkFromHereButton: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage

    var body: some View {
        if let thread = app.chat.forkableThread(at: message) {
            Button {
                Task { await app.chat.fork(thread, from: message) }
            } label: {
                Label("Fork from here", systemImage: "arrow.triangle.branch")
            }
            .disabled(!app.chat.canFork(thread))
        }
    }
}
