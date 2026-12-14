// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVFoundation
import SwiftUI

/// Records an audio clip for a model that takes audio, to check by playing
/// it before it is attached.
struct AudioClipSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var recorder: AudioClipRecorder
    /// Attaches the WAV file under the name given; returns why it was
    /// refused, if it was.
    private let onAttach: (Data, String) -> String?

    init(maxBytes: Int, onAttach: @escaping (Data, String) -> String?) {
        _recorder = State(initialValue: AudioClipRecorder(maxBytes: maxBytes))
        self.onAttach = onAttach
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                if recorder.phase == .denied {
                    denied
                } else {
                    controls
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Record audio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        // A swipe would lose the recording.
        .interactiveDismissDisabled(recorder.phase == .recording || recorder.phase == .recorded)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { recorder.leaveForeground() }
        }
        .onAppear { recorder.prepare() }
        .onDisappear { recorder.release() }
    }

    @ViewBuilder
    private var controls: some View {
        Text(timeText)
            .font(.system(size: 44, weight: .light, design: .rounded).monospacedDigit())
            .foregroundStyle(Theme.foreground)
            .accessibilityLabel(Duration.seconds(recorder.elapsed).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))

        LevelMeter(level: recorder.phase == .recording ? recorder.level : 0)

        if recorder.phase == .recorded {
            HStack(spacing: 12) {
                Button("Discard", role: .destructive) { recorder.discard() }
                    .buttonStyle(.bordered)
                Button {
                    recorder.togglePlayback()
                } label: {
                    Label(recorder.isPlaying ? "Pause" : "Play", systemImage: recorder.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.bordered)
                .tint(Theme.foreground)
                Button("Attach", action: attach)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.primary)
            }
            .controlSize(.large)
        } else {
            let recording = recorder.phase == .recording
            Button {
                if recording {
                    recorder.stop()
                } else {
                    Task { await recorder.record() }
                }
                Haptics.tap()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(Theme.border, lineWidth: 4)
                    RoundedRectangle(cornerRadius: recording ? 6 : 28, style: .continuous)
                        .fill(Theme.destructive)
                        .frame(width: recording ? 28 : 56, height: recording ? 28 : 56)
                }
                .frame(width: 72, height: 72)
                .animation(.easeInOut(duration: 0.15), value: recording)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(recording ? "Stop recording" : "Record")
        }

        Text(recorder.notice ?? (recorder.phase == .idle ? "Up to \(limitText) of audio" : " "))
            .font(.footnote)
            .foregroundStyle(Theme.mutedForeground)
            .multilineTextAlignment(.center)
    }

    private var denied: some View {
        VStack(spacing: 14) {
            Image(systemName: "mic.slash")
                .font(.system(size: 32))
                .foregroundStyle(Theme.mutedForeground)
            Text("Unsloth Studio isn't allowed to use the microphone. Turn on Microphone in Settings to record audio.")
                .font(.subheadline)
                .foregroundStyle(Theme.foreground)
                .multilineTextAlignment(.center)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.primary)
        }
    }

    private var timeText: String {
        let format = Duration.TimeFormatStyle(pattern: .minuteSecond)
        let elapsed = Duration.seconds(recorder.elapsed).formatted(format)
        guard recorder.phase == .recorded else { return elapsed }
        return "\(elapsed) / \(Duration.seconds(recorder.duration).formatted(format))"
    }

    private var limitText: String {
        Duration.seconds(recorder.maxSeconds).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
    }

    private func attach() {
        guard let clip = recorder.clip else { return }
        if let refusal = onAttach(clip, AudioClip.recordingName()) {
            recorder.notice = refusal
        } else {
            dismiss()
        }
    }
}

/// The input level as a row of bars.
private struct LevelMeter: View {
    let level: Double
    private let bars = 16

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<bars, id: \.self) { index in
                Capsule()
                    .fill(Double(index) < level * Double(bars) ? Theme.primary : Theme.secondary)
                    .frame(width: 6, height: 22)
            }
        }
        .animation(.linear(duration: 0.1), value: level)
        .accessibilityHidden(true)
    }
}

/// Records one clip as the web app records one: 16 kHz 16-bit mono WAV,
/// stopped when it would pass the room left under the per-message limit.
@MainActor
@Observable
final class AudioClipRecorder {
    enum Phase: Equatable {
        case idle
        case recording
        /// The clip is ready to play, discard or attach.
        case recorded
        /// The microphone is not allowed.
        case denied
    }

    private(set) var phase = Phase.idle
    /// Seconds recorded, or played back.
    private(set) var elapsed: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// Input level, 0 to 1.
    private(set) var level: Double = 0
    private(set) var isPlaying = false
    /// The recording as a WAV file.
    private(set) var clip: Data?
    var notice: String?

    @ObservationIgnored private let maxBytes: Int
    @ObservationIgnored private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("recording-\(UUID().uuidString).wav")
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var holdsAudio = false
    @ObservationIgnored private var released = false

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    /// Seconds that fit in the room, less one for the buffer in flight, as
    /// in the web app.
    var maxSeconds: TimeInterval {
        TimeInterval(max(1, (maxBytes - AudioClip.wavHeaderBytes) / (AudioClip.sampleRate * 2) - 1))
    }

    /// Other audio stops as the sheet opens, not on Record: read-aloud lets
    /// go of the audio session a moment after it stops, which would end a
    /// recording just started.
    func prepare() {
        ReplySpeaker.shared.stop()
        ReplyAudioPlayer.shared.stop()
        if AVAudioApplication.shared.recordPermission == .denied { phase = .denied }
    }

    func record() async {
        guard phase == .idle else { return }
        notice = nil
        switch AVAudioApplication.shared.recordPermission {
        case .denied:
            phase = .denied
            return
        case .undetermined:
            guard await AVAudioApplication.requestRecordPermission() else {
                phase = .denied
                return
            }
        default:
            break
        }
        guard phase == .idle, !released else { return }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioClip.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        // A reply read aloud automatically may have started since the sheet opened.
        ReplySpeaker.shared.stop()
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
            try audio.setActive(true)
            holdsAudio = true
            let recorder = try AVAudioRecorder(url: file, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record(forDuration: maxSeconds) else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
        } catch {
            notice = "Could not access the microphone."
            releaseAudio()
            return
        }
        phase = .recording
        elapsed = 0
        tick()
    }

    /// `reachedLimit`: the recorder stopped itself at the room left.
    func stop(reachedLimit: Bool = false) {
        guard phase == .recording else { return }
        recorder?.stop()
        recorder = nil
        ticker?.cancel()
        level = 0
        let wav = Self.wav(of: file, maxBytes: maxBytes)
        try? FileManager.default.removeItem(at: file)
        guard let wav else {
            phase = .idle
            elapsed = 0
            notice = "Nothing was recorded."
            return
        }
        clip = wav
        duration = Double(wav.count - AudioClip.wavHeaderBytes) / Double(AudioClip.sampleRate * 2)
        elapsed = 0
        phase = .recorded
        if reachedLimit { notice = "Recording stopped at the \(AudioClip.maxBytesLabel) audio limit." }
    }

    func togglePlayback() {
        if let player, player.isPlaying {
            player.pause()
            isPlaying = false
            ticker?.cancel()
            return
        }
        if player == nil {
            guard let clip, let created = try? AVAudioPlayer(data: clip) else {
                notice = "This recording can't be played."
                return
            }
            player = created
        }
        isPlaying = player?.play() ?? false
        if isPlaying { tick() }
    }

    func discard() {
        player?.stop()
        player = nil
        ticker?.cancel()
        isPlaying = false
        clip = nil
        elapsed = 0
        duration = 0
        notice = nil
        phase = .idle
    }

    /// Recording stops, keeping what was recorded, and playback pauses.
    func leaveForeground() {
        if phase == .recording {
            stop()
        } else if isPlaying {
            togglePlayback()
        }
    }

    /// Lets go of the microphone and the recording when the sheet closes.
    func release() {
        released = true
        recorder?.stop()
        recorder = nil
        player?.stop()
        player = nil
        ticker?.cancel()
        try? FileManager.default.removeItem(at: file)
        releaseAudio()
    }

    private func releaseAudio() {
        guard holdsAudio else { return }
        holdsAudio = false
        let audio = AVAudioSession.sharedInstance()
        guard (try? audio.setActive(false, options: .notifyOthersOnDeactivation)) != nil else { return }
        try? audio.setCategory(.soloAmbient)
    }

    private func tick() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.update()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func update() {
        if let recorder {
            // Stopped at the limit, or by an interruption such as a call.
            guard recorder.isRecording else { return stop(reachedLimit: elapsed >= maxSeconds - 0.5) }
            recorder.updateMeters()
            elapsed = recorder.currentTime
            level = min(1, max(0, (Double(recorder.averagePower(forChannel: 0)) + 50) / 50))
        } else if let player {
            elapsed = player.currentTime
            if !player.isPlaying {
                isPlaying = false
                elapsed = 0
                ticker?.cancel()
            }
        }
    }

    /// The recorder's file as a WAV with the web app's plain header, cut to
    /// `maxBytes`; nil when nothing was recorded.
    private static func wav(of url: URL, maxBytes: Int) -> Data? {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
              file.length > 0, file.processingFormat.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil,
              let channel = buffer.int16ChannelData else { return nil }
        let frames = min(Int(buffer.frameLength), (maxBytes - AudioClip.wavHeaderBytes) / 2)
        guard frames > 0 else { return nil }
        return AudioClip.wav(samples: Data(bytes: channel[0], count: frames * 2), sampleRate: Int(file.processingFormat.sampleRate))
    }
}
