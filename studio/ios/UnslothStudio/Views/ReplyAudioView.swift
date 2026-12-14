// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVFoundation
import SwiftUI

/// The audio of a spoken reply: a play/pause button and the time played.
struct ReplyAudioView: View {
    /// Names the clip among the replies on screen.
    let clipID: String
    /// A `data:audio/…` URL.
    let source: String

    @Environment(AppModel.self) private var app
    @State private var failed = false

    var body: some View {
        let audio = ReplyAudioPlayer.shared
        let loaded = audio.clipID == clipID
        let playing = loaded && audio.isPlaying
        HStack(spacing: 10) {
            Button {
                let title = app.chat.currentThread?.title ?? ""
                failed = !audio.toggle(clipID, source: source, title: title.isEmpty ? "Audio" : title)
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
/// read-aloud starts and when its clip leaves the screen, and goes on in the
/// background, as read-aloud does, with play and pause on the lock screen.
@MainActor
@Observable
final class ReplyAudioPlayer {
    static let shared = ReplyAudioPlayer()

    /// The clip loaded in the player.
    private(set) var clipID: String?
    private(set) var isPlaying = false

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private let delegate = AudioPlayerDelegate()
    /// The name on the lock screen.
    @ObservationIgnored private var title = ""

    private init() {
        delegate.onEnd = { [weak self] player in self?.ended(player) }
        // A call or another app's audio stops the clip, as it does read-aloud.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    var currentTime: TimeInterval { player?.currentTime ?? 0 }
    var duration: TimeInterval { player?.duration ?? 0 }

    /// Plays or pauses the clip, shown on the lock screen as `title`.
    /// Returns false when its audio cannot be read.
    func toggle(_ clipID: String, source: String, title: String) -> Bool {
        if clipID == self.clipID, player != nil {
            if isPlaying { pause() } else { play() }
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
        self.title = title
        play()
        return true
    }

    private func play() {
        guard let player, !isPlaying else { return }
        activateAudio()
        isPlaying = player.play()
        guard isPlaying else { return }
        // Shown afresh each time: an ended clip has no card left.
        NowPlaying.show(for: self, title: title, duration: player.duration) { [weak self] command in
            guard let self else { return }
            switch command {
            case .play: play()
            case .pause: pause()
            case .toggle: isPlaying ? pause() : play()
            case .stop: stop()
            }
        }
        NowPlaying.update(for: self, playing: true, elapsed: player.currentTime)
    }

    private func pause() {
        guard let player, isPlaying else { return }
        player.pause()
        isPlaying = false
        // Paused, as stopped, it holds no audio in the background.
        releaseAudio()
        NowPlaying.update(for: self, playing: false, elapsed: player.currentTime)
    }

    /// Stops the clip playing, or only `clipID` when given.
    func stop(_ clipID: String? = nil) {
        guard let player, clipID == nil || clipID == self.clipID else { return }
        player.stop()
        self.player = nil
        self.clipID = nil
        isPlaying = false
        releaseAudio()
        NowPlaying.clear(for: self)
    }

    private func ended(_ player: AVAudioPlayer) {
        guard player === self.player else { return }
        player.currentTime = 0
        isPlaying = false
        releaseAudio()
        NowPlaying.clear(for: self)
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
