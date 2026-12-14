// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Videos for a model that reads them, checked and sent as the web app
/// checks and sends them.
extension ChatStore {
    /// A loaded model that reads video (`has_video_input`), or a connection
    /// the server forwards video to.
    var canAttachVideo: Bool {
        if let cloudModel { return VideoClip.connectionTakesVideo(cloudModel) }
        return status?.hasVideoInput == true
    }

    /// A turn with a video the model can't take is not sent, as in the web
    /// app; returns whether it was refused. `turn` is the attachments of the
    /// question being answered.
    func refusesVideo(_ turn: [MessageAttachment]) -> Bool {
        let count = turn.filter { $0.videoClipData != nil }.count
        guard count > 0 else { return false }
        if !canAttachVideo {
            banner = "\(activeModelShortTitle) cannot accept video. Load a model that reads video, or remove the video."
            return true
        }
        if count > 1 {
            banner = "Only one video can be attached per message."
            return true
        }
        return false
    }

    /// The earlier turn whose video a GGUF model sees again when the turn
    /// being answered has none, as the web app replays it, as a data URL.
    func videoReplay(in history: [ChatMessage]) -> (id: String, url: String)? {
        guard cloudModel == nil, let status, status.isGGUF, status.hasVideoInput,
              let current = history.lastIndex(where: { $0.role == .user }),
              history[current].videoClips.isEmpty,
              let earlier = history[..<current].last(where: { $0.role == .user && !$0.videoClips.isEmpty }),
              let video = earlier.attachments.first(where: { $0.videoClipData != nil }),
              let data = video.videoClipData else { return nil }
        return (earlier.id, "data:\(video.videoMIMEType);base64,\(data)")
    }

    /// The video of the turn being answered goes out as `video_base64`,
    /// never inside the messages, as in the web app.
    func applyVideoClip(history: [ChatMessage], to payload: inout [String: Any]) {
        guard let clip = history.last(where: { $0.role == .user })?.videoClips.first else { return }
        payload["video_base64"] = clip
    }
}
