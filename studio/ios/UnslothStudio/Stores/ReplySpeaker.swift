// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVFoundation
import Observation

/// Reads one reply aloud with the device's voices. Reading stops when the
/// chat changes, the reply leaves the screen (deleted, regenerated, another
/// version shown), a new reply starts in the chat, a call or another app's
/// audio interrupts it or the account signs out.
/// It goes on with the phone locked or the app in the background, through
/// the app's background audio mode.
@MainActor
@Observable
final class ReplySpeaker {
    static let shared = ReplySpeaker()

    /// The reply being read.
    private(set) var messageID: String?

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let delegate = SpeechDelegate()
    @ObservationIgnored private var utterance: AVSpeechUtterance?
    @ObservationIgnored private weak var chat: ChatStore?
    @ObservationIgnored private var threadID: String?
    @ObservationIgnored private var session: UUID?
    /// Replies already running when reading started; any other is new.
    @ObservationIgnored private var runningReplies = Set<String>()
    /// Bumped whenever reading starts or ends, so a watch left from an
    /// earlier reading lapses.
    @ObservationIgnored private var generation = 0

    private init() {
        synthesizer.delegate = delegate
        delegate.onEnd = { [weak self] utterance in self?.ended(utterance) }
        // A call or another app's audio takes the audio session; reading
        // does not pick up again after it, so it ends there.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func isReading(_ message: ChatMessage) -> Bool {
        messageID == message.id
    }

    func read(_ message: ChatMessage, in chat: ChatStore) {
        stop()
        let text = ReplySpeech.plainText(message.text)
        guard !text.isEmpty else {
            chat.banner = "This reply has no text to read aloud."
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = ReplySpeech.voice(for: ReplySpeech.language(of: text))
        // Spoken audio plays with the ringer switch off, as in other apps
        // that read aloud, and lowers other audio meanwhile.
        ReplyAudioPlayer.shared.stop()
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try? audio.setActive(true)

        self.chat = chat
        threadID = chat.currentThreadID
        session = chat.session
        runningReplies = Set(chat.replies.keys)
        self.utterance = utterance
        messageID = message.id
        generation += 1
        synthesizer.speak(utterance)
        watch(generation)
    }

    func stop() {
        guard messageID != nil else { return }
        finish()
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func finish() {
        messageID = nil
        utterance = nil
        chat = nil
        runningReplies = []
        generation += 1
    }

    private func ended(_ utterance: AVSpeechUtterance) {
        if utterance === self.utterance { finish() }
        releaseAudio(generation)
    }

    /// Other audio comes back up, and the app's audio is as before. The
    /// synthesizer can hold the output for a moment after it reports the
    /// end, so a refused release is tried again.
    private func releaseAudio(_ generation: Int, attempt: Int = 0) {
        // A spoken reply's audio may have started meanwhile; releasing
        // the session would stop it.
        guard generation == self.generation, messageID == nil, !ReplyAudioPlayer.shared.isPlaying else { return }
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(.soloAmbient)
        } catch {
            guard attempt < 4 else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.releaseAudio(generation, attempt: attempt + 1)
            }
        }
    }

    /// Checks the chat now and again after each change that matters.
    private func watch(_ generation: Int) {
        guard generation == self.generation, messageID != nil else { return }
        let keepsReading = withObservationTracking {
            stillApplies()
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch(generation) }
        }
        if !keepsReading { stop() }
    }

    private func stillApplies() -> Bool {
        guard let chat, let messageID, chat.session == session, chat.currentThreadID == threadID,
              chat.messages.contains(where: { $0.id == messageID }) else { return false }
        return !chat.replies.contains { $0.value.threadID == threadID && !runningReplies.contains($0.key) }
    }
}

/// Hands the synthesizer's end of speech, finished or cancelled, to the
/// speaker on the main actor.
private final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var onEnd: (@MainActor (AVSpeechUtterance) -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        report(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        report(utterance)
    }

    private func report(_ utterance: AVSpeechUtterance) {
        Task { @MainActor [onEnd] in onEnd?(utterance) }
    }
}
