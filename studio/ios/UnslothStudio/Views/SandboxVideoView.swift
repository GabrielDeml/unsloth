// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVKit
import Combine
import SwiftUI

/// A video a tool wrote into the chat's sandbox, played in the reply with
/// the system controls, as the web app shows it. It never starts by itself,
/// so it makes no sound until it is played. Its file chip under the card
/// still opens it in Quick Look, to share or save.
struct SandboxVideoView: View {
    let file: SandboxFile
    /// The call that wrote it: a later call can write over the same file.
    let callID: String

    @Environment(AppModel.self) private var app
    @State private var player: AVPlayer?
    @State private var aspectRatio: CGFloat = 16 / 9
    @State private var loading = false
    @State private var failed = false
    @State private var holdsAudio = false
    /// The person tapped Play; until then nothing is downloaded, as the
    /// transcript draws every reply in the chat at once.
    @State private var requested = false

    private static let maxHeight: CGFloat = 420

    /// Formats iOS plays, small enough to fetch.
    static func plays(_ file: SandboxFile) -> Bool {
        ["mp4", "m4v", "mov"].contains((file.fileName as NSString).pathExtension.lowercased())
            && (file.size ?? 0) <= SandboxFileDownloads.sizeLimit
    }

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .frame(maxWidth: Self.maxHeight * aspectRatio)
                    .onReceive(player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { status in
                        // Not while it waits for data: it is about to play.
                        if status != .waitingToPlayAtSpecifiedRate { playing(status == .playing) }
                    }
            } else {
                placeholder
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(callID)|\(file.id)|\(requested)") { await load() }
        // Read-aloud or a spoken reply's audio takes over from the video.
        .onChange(of: ReplySpeaker.shared.messageID) { _, reading in
            if reading != nil, holdsAudio { player?.pause() }
        }
        .onChange(of: ReplyAudioPlayer.shared.isPlaying) { _, clipPlaying in
            if clipPlaying, holdsAudio { player?.pause() }
        }
        .onDisappear {
            player?.pause()
            playing(false)
        }
    }

    private var placeholder: some View {
        Button {
            requested = true
        } label: {
            Theme.secondary
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: Self.maxHeight * 16 / 9)
                .overlay {
                    if loading {
                        ProgressView()
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: failed ? "arrow.clockwise" : "play.circle.fill")
                                .font(.system(size: failed ? 20 : 40))
                            Text(failed ? "Couldn't load the video. Tap to try again." : placeholderText)
                                .font(.footnote)
                                .multilineTextAlignment(.center)
                        }
                        .foregroundStyle(Theme.mutedForeground)
                        .padding(12)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .accessibilityHint("Downloads the video and plays it")
    }

    private var placeholderText: String {
        guard let size = file.size else { return "Play video" }
        return "Play video · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    /// A video already downloaded is drawn paused; one the person asked
    /// for is downloaded and plays once it is here.
    private func load() async {
        guard player == nil else { return }
        let key = "\(callID)|\(file.id)"
        var url = SandboxVideoFiles.kept[key].flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        if url == nil {
            guard requested else { return }
            loading = true
            failed = false
            // Says in the chat's banner why it could not be fetched.
            url = await SandboxFileDownloads.open(file, for: app.chat)
            loading = false
        }
        guard let url else {
            failed = !Task.isCancelled
            // Another tap tries again.
            requested = false
            return
        }
        SandboxVideoFiles.kept[key] = url
        let asset = AVURLAsset(url: url)
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let shown = size.applying(transform)
            if shown.width != 0, shown.height != 0 { aspectRatio = abs(shown.width / shown.height) }
        }
        guard !Task.isCancelled else { return }
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        self.player = player
        if requested { player.play() }
    }

    /// Plays with the ringer switch off, as spoken replies do, and stops
    /// the app's other audio first.
    private func playing(_ isPlaying: Bool) {
        let audio = AVAudioSession.sharedInstance()
        if isPlaying, !holdsAudio {
            // A muted video leaves read-aloud and the audio as they are.
            guard let player, !player.isMuted else { return }
            holdsAudio = true
            if let other = SandboxVideoFiles.playing, other !== player { other.pause() }
            SandboxVideoFiles.playing = player
            ReplySpeaker.shared.stop()
            ReplyAudioPlayer.shared.stop()
            try? audio.setCategory(.playback, mode: .moviePlayback)
            try? audio.setActive(true)
        } else if !isPlaying, holdsAudio {
            holdsAudio = false
            // Another video, read-aloud or a clip has the audio now.
            guard SandboxVideoFiles.playing === player else { return }
            SandboxVideoFiles.playing = nil
            guard ReplySpeaker.shared.messageID == nil, !ReplyAudioPlayer.shared.isPlaying else { return }
            guard (try? audio.setActive(false, options: .notifyOthersOnDeactivation)) != nil else { return }
            try? audio.setCategory(.soloAmbient)
        }
    }
}

/// Videos already downloaded, so one drawn again plays at once. The files
/// go with the other sandbox downloads when the chat closes.
@MainActor
enum SandboxVideoFiles {
    static var kept: [String: URL] = [:]
    /// The video playing with the app's audio.
    static weak var playing: AVPlayer?
}
