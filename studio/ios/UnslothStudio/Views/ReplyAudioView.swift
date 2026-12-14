// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVFoundation
import SwiftUI
import UIKit

/// The audio of a spoken reply: a play/pause button and the time played.
struct ReplyAudioView: View {
    /// Names the clip among the replies on screen.
    let clipID: String
    /// A `data:audio/…` URL.
    let source: String

    @State private var failed = false

    var body: some View {
        let audio = ReplyAudioPlayer.shared
        let loaded = audio.clipID == clipID
        let playing = loaded && audio.isPlaying
        HStack(spacing: 10) {
            Button {
                failed = !audio.toggle(clipID, source: source)
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(Theme.secondary, in: Circle())
                    .contentShape(Circle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.foreground)
            .disabled(failed)
            .accessibilityLabel(playing ? "Pause audio" : "Play audio")

            if failed {
                Text("This audio can't be played")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mutedForeground)
            } else if playing {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    timeText(audio)
                }
            } else if loaded {
                timeText(audio)
            } else {
                Text("Audio")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mutedForeground)
            }
        }
        .onDisappear { audio.stop(clipID) }
    }

    private func timeText(_ audio: ReplyAudioPlayer) -> some View {
        let format = Duration.TimeFormatStyle(pattern: .minuteSecond)
        return Text("\(Duration.seconds(audio.currentTime).formatted(format)) / \(Duration.seconds(audio.duration).formatted(format))")
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(Theme.mutedForeground)
    }
}

/// Plays one spoken reply's audio at a time. It stops when another clip or
/// read-aloud starts, when its clip leaves the screen and when the app leaves
/// the foreground.
@MainActor
@Observable
final class ReplyAudioPlayer {
    static let shared = ReplyAudioPlayer()

    /// The clip loaded in the player.
    private(set) var clipID: String?
    private(set) var isPlaying = false

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private let delegate = AudioPlayerDelegate()

    private init() {
        delegate.onEnd = { [weak self] player in self?.ended(player) }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    var currentTime: TimeInterval { player?.currentTime ?? 0 }
    var duration: TimeInterval { player?.duration ?? 0 }

    /// Plays or pauses the clip. Returns false when its audio cannot be read.
    func toggle(_ clipID: String, source: String) -> Bool {
        if clipID == self.clipID, let player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
            } else {
                activateAudio()
                isPlaying = player.play()
            }
            return true
        }
        stop()
        ReplySpeaker.shared.stop()
        guard let comma = source.firstIndex(of: ","),
              let data = Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters),
              let player = try? AVAudioPlayer(data: data) else { return false }
        player.delegate = delegate
        self.player = player
        self.clipID = clipID
        activateAudio()
        isPlaying = player.play()
        return true
    }

    /// Stops the clip playing, or only `clipID` when given.
    func stop(_ clipID: String? = nil) {
        guard let player, clipID == nil || clipID == self.clipID else { return }
        player.stop()
        self.player = nil
        self.clipID = nil
        isPlaying = false
        releaseAudio()
    }

    private func ended(_ player: AVAudioPlayer) {
        guard player === self.player else { return }
        player.currentTime = 0
        isPlaying = false
        releaseAudio()
    }

    /// Plays with the ringer switch off, as read-aloud does.
    private func activateAudio() {
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback)
        try? audio.setActive(true)
    }

    private func releaseAudio() {
        let audio = AVAudioSession.sharedInstance()
        guard (try? audio.setActive(false, options: .notifyOthersOnDeactivation)) != nil else { return }
        try? audio.setCategory(.soloAmbient)
    }
}

/// Hands the end of a clip to the player on the main actor.
private final class AudioPlayerDelegate: NSObject, AVAudioPlayerDelegate {
    var onEnd: (@MainActor (AVAudioPlayer) -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [onEnd] in onEnd?(player) }
    }
}
