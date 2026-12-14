// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVFoundation
import UIKit

extension ChatStore {
    /// Reads a reply aloud as it ends when Read aloud settings ask for it, as
    /// the web app does: only a reply that finished whole, the last one of
    /// the chat on screen with the app in front, and never over a reading,
    /// a clip or another app's audio. The reading then stops as one started
    /// by hand does.
    func readAloudIfWanted(_ reply: ReplyFollower) {
        guard ReadAloudSettings.readsAutomatically,
              UIApplication.shared.applicationState == .active,
              reply.threadID == currentThreadID,
              let shown = messages.last, shown.id == reply.message.id, shown.role == .assistant,
              !reply.stopRequested, !shown.isStreaming, shown.errorText == nil, shown.incompleteReason == nil,
              reply.run.map({ $0.status == "completed" }) ?? reply.isLive,
              // A reply picked up from the server had ended before it was
              // seen when its run gained no events after the catch-up, and
              // may have ended while the app was away.
              reply.startedHere || (!reply.followedWhileAway && reply.catchUpSeq > 0
                  && (reply.run?.lastEventSeq ?? 0) > reply.catchUpSeq),
              // A queued follow-up goes out now, which would cut the reading off.
              followUps.entries[reply.threadID].map({ $0.state == .returned }) ?? true else { return }
        let speaker = ReplySpeaker.shared
        let audio = AVAudioSession.sharedInstance()
        // A recording holds the session as play-and-record.
        guard speaker.messageID == nil, !speaker.isPreviewing, !ReplyAudioPlayer.shared.isPlaying,
              !audio.isOtherAudioPlaying, audio.category != .playAndRecord,
              !ReplySpeech.plainText(shown.displayText(speaker: speakerName(of: shown))).isEmpty else { return }
        speaker.read(shown, in: self)
    }
}
