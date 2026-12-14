// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import MediaPlayer

/// The lock-screen and Control Center card for read-aloud or a reply's
/// audio, with play, pause and stop. It belongs to one player at a time and
/// is cleared, with its command handlers, when that player is done, so no
/// stale card stays and no handler keeps the app around.
@MainActor
enum NowPlaying {
    enum Command { case play, pause, toggle, stop }

    private static var owner: ObjectIdentifier?
    private static var handlers: [(MPRemoteCommand, Any)] = []

    /// Shows the card for `owner`, playing, and sends it the commands.
    /// `duration` is given for a clip, which then shows its progress.
    /// Shown again by the same owner, as a resumed clip is, it keeps the
    /// handlers it has rather than swapping them inside their own call.
    static func show(
        for owner: AnyObject, title: String, duration: TimeInterval? = nil,
        handle: @escaping @MainActor (Command) -> Void
    ) {
        if self.owner != ObjectIdentifier(owner) {
            clear()
            self.owner = ObjectIdentifier(owner)
            let center = MPRemoteCommandCenter.shared()
            let commands: [(MPRemoteCommand, Command)] = [
                (center.playCommand, .play), (center.pauseCommand, .pause),
                (center.togglePlayPauseCommand, .toggle), (center.stopCommand, .stop),
            ]
            for (command, action) in commands {
                command.isEnabled = true
                let handler = command.addTarget { _ in
                    MainActor.assumeIsolated { handle(action) }
                    return .success
                }
                handlers.append((command, handler))
            }
            for command in [
                center.nextTrackCommand, center.previousTrackCommand, center.skipForwardCommand,
                center.skipBackwardCommand, center.seekForwardCommand, center.seekBackwardCommand,
                center.changePlaybackPositionCommand,
            ] {
                command.isEnabled = false
            }
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Unsloth",
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
        ]
        if let duration {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = 0.0
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Marks `owner`'s card playing or paused, at `elapsed` for a clip.
    static func update(for owner: AnyObject, playing: Bool, elapsed: TimeInterval? = nil) {
        guard self.owner == ObjectIdentifier(owner), var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
        if let elapsed { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Clears the card if `owner` still has it.
    static func clear(for owner: AnyObject) {
        guard self.owner == ObjectIdentifier(owner) else { return }
        clear()
    }

    private static func clear() {
        // Turned off too, so a card the system still shows offers nothing.
        for (command, handler) in handlers {
            command.removeTarget(handler)
            command.isEnabled = false
        }
        handlers = []
        owner = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
