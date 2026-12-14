// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVFoundation
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// The audio of a spoken reply: a play/pause button, once played a seek bar
/// with the time, and Share for the clip's file.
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
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    position(audio)
                }
            } else if loaded {
                position(audio)
            } else {
                Text("Audio")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mutedForeground)
            }

            if !failed {
                ShareLink(item: ReplyAudioFile(source: source), preview: SharePreview("Audio")) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.iconForeground)
                .accessibilityLabel("Share audio")
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
        .onDisappear { audio.stop(clipID) }
    }

    /// The seek bar, with the time played and the clip's length under it.
    private func position(_ audio: ReplyAudioPlayer) -> some View {
        let time = audio.currentTime
        let duration = audio.duration
        return VStack(spacing: 2) {
            Slider(
                value: Binding(get: { audio.currentTime }, set: { audio.seek(clipID, to: $0) }),
                in: 0...max(duration, 0.1)
            )
            .tint(Theme.foreground)
            .accessibilityLabel("Position")
            .accessibilityValue("\(Self.formatted(time)) of \(Self.formatted(duration))")
            HStack {
                Text(Self.formatted(time))
                Spacer()
                Text(Self.formatted(duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Theme.mutedForeground)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private static func formatted(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

/// A clip for the share sheet, written to a file only when a target asks
/// for it, under the web app's download name.
private struct ReplyAudioFile: Transferable {
    let source: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .audio) { item in
            SentTransferredFile(try item.write())
        }
    }

    /// The share sheet copies the file, so the folder is replaced each time.
    private func write() throws -> URL {
        guard let data = ReplyAudioPlayer.data(of: source) else { throw CocoaError(.fileReadCorruptFile) }
        let type = source.dropFirst("data:".count).prefix { $0 != ";" && $0 != "," }
        let ext = UTType(mimeType: String(type))?.preferredFilenameExtension ?? "wav"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReplyAudio", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("generated-audio.\(ext)")
        try data.write(to: file)
        return file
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
    /// Counts seeks, so the time shown for a paused clip follows one.
    private var seeks = 0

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

    var currentTime: TimeInterval {
        _ = seeks
        return player?.currentTime ?? 0
    }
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
        guard let data = Self.data(of: source), let player = try? AVAudioPlayer(data: data) else { return false }
        player.delegate = delegate
        self.player = player
        self.clipID = clipID
        self.title = title
        play()
        return true
    }

    /// The bytes of a `data:audio/…;base64,` URL.
    nonisolated static func data(of source: String) -> Data? {
        guard let comma = source.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }

    /// Moves the clip, when it is the one loaded, to `time`; the lock
    /// screen's position follows.
    func seek(_ clipID: String, to time: TimeInterval) {
        guard clipID == self.clipID, let player else { return }
        player.currentTime = min(max(time, 0), player.duration)
        seeks += 1
        NowPlaying.update(for: self, playing: isPlaying, elapsed: player.currentTime)
    }

    private func play() {
        guard let player, !isPlaying else { return }
        // Seeked to the end, it plays again from the start.
        if player.currentTime >= player.duration { player.currentTime = 0 }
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
