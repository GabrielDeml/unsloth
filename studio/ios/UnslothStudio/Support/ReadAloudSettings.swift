// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVFoundation
import Foundation

/// How replies are read aloud on this device: the voice for each language,
/// the speed, and whether a reply is read as soon as it finishes. Kept on
/// the device, as the web app keeps its own: its voices are the browser's.
enum ReadAloudSettings {
    static let automaticKey = "readAloud.automatic"
    static let speedKey = "readAloud.speed"
    private static let voicesKey = "readAloud.voices"

    /// The web app's range, in times the voice's usual pace.
    static let speeds: ClosedRange<Double> = 0.5...2

    /// Off until turned on, as in the web app.
    static var readsAutomatically: Bool {
        UserDefaults.standard.bool(forKey: automaticKey)
    }

    static var speed: Double {
        let saved = UserDefaults.standard.double(forKey: speedKey)
        return saved == 0 ? 1 : min(max(saved, speeds.lowerBound), speeds.upperBound)
    }

    /// The synthesizer's rate for the speed.
    static var rate: Float {
        min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(speed))
    }

    /// Chosen voice identifiers by language ("en").
    static var voiceIDs: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: voicesKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: voicesKey) }
    }

    /// The voice chosen for `language`; nil when none is, or it has been
    /// removed from the device.
    static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        voiceIDs[ReplySpeech.base(language)].flatMap(AVSpeechSynthesisVoice.init(identifier:))
    }
}
