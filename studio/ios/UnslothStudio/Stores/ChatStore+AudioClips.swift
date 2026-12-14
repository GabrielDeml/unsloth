// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Audio clips for a loaded model that takes audio, checked and sent as the
/// web app checks and sends them.
extension ChatStore {
    /// A connection's model never takes clips here, as in the web app.
    var canAttachAudio: Bool { cloudModel == nil && status?.hasAudioInput == true }

    var maxAudioClips: Int { status?.isMLX == true ? 1 : AudioClip.maxClips }

    /// Why a clip of `bytes` can't join `attached`, worded as in the web
    /// app; nil when it can.
    func audioAddError(attached: [MessageAttachment], bytes: Int) -> String? {
        let clips = attached.filter { $0.audioClipData != nil }
        let total = clips.reduce(0) { $0 + $1.audioClipBytes }
        if clips.count >= maxAudioClips {
            return maxAudioClips == 1
                ? "This model takes one audio file per message. Load a GGUF model to send several."
                : "Up to \(maxAudioClips) audio files can be attached per message."
        }
        if !clips.isEmpty, total + bytes > AudioClip.maxBytes {
            return "Audio files together exceed the \(AudioClip.maxBytesLabel) per-message limit."
        }
        if bytes > AudioClip.maxBytes { return "Audio size exceeds the \(AudioClip.maxBytesLabel) limit." }
        return nil
    }

    /// A turn whose clips the model can't take is not sent, as in the web
    /// app; returns whether it was refused. `turn` is the attachments of
    /// the question being answered.
    func refusesAudio(_ turn: [MessageAttachment]) -> Bool {
        let count = turn.filter { $0.audioClipData != nil }.count
        guard count > 0 else { return false }
        if !canAttachAudio {
            banner = "\(activeModelShortTitle) cannot accept audio. Load an audio-input model, or remove the audio file."
            return true
        }
        if count > 1, status?.isMLX == true {
            banner = "\(activeModelShortTitle) takes one audio file per message. "
                + "Remove the extra audio files, or load a GGUF model to send several."
            return true
        }
        return false
    }

    /// The earlier turn whose clips a GGUF model hears again when the turn
    /// being answered has none, so it can still be asked about them: the
    /// latest one with clips, as the web app replays it (`studio_replay`).
    func audioReplay(in history: [ChatMessage]) -> (id: String, clips: [String])? {
        guard cloudModel == nil, let status, status.isGGUF, status.hasAudioInput,
              let current = history.lastIndex(where: { $0.role == .user }),
              history[current].audioClips.isEmpty else { return nil }
        guard let earlier = history[..<current].last(where: { $0.role == .user && !$0.audioClips.isEmpty }) else {
            return nil
        }
        return (earlier.id, earlier.audioClips)
    }

    /// The clips of the turn being answered go out as `audio_base64` and
    /// `extra_audio_base64`, never inside the messages, as in the web app.
    func applyAudioClips(history: [ChatMessage], to payload: inout [String: Any]) {
        guard cloudModel == nil, let clips = history.last(where: { $0.role == .user })?.audioClips,
              let first = clips.first else { return }
        payload["audio_base64"] = first
        if clips.count > 1 { payload["extra_audio_base64"] = Array(clips.dropFirst()) }
    }
}
