// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import AVFoundation
import SwiftUI

/// Read aloud on this device: replies read as they finish, the voice and
/// the speed.
struct ReadAloudSettingsView: View {
    @AppStorage(ReadAloudSettings.automaticKey) private var readsAutomatically = false
    @AppStorage(ReadAloudSettings.speedKey) private var speed = 1.0
    /// Read again on return from the voice list.
    @State private var voiceName = ""

    var body: some View {
        let speaker = ReplySpeaker.shared
        Form {
            Section {
                Toggle("Read replies automatically", isOn: $readsAutomatically)
            } footer: {
                Text("Reads each reply aloud as soon as it finishes in the chat on screen, unless other audio is playing.")
            }

            Section {
                NavigationLink {
                    ReadAloudVoicesView()
                } label: {
                    LabeledContent("Voice", value: voiceName)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Speed")
                        Spacer()
                        Text(speed.formatted(.number.precision(.fractionLength(2))) + "×")
                            .monospacedDigit()
                            .foregroundStyle(Theme.mutedForeground)
                    }
                    Slider(value: $speed, in: ReadAloudSettings.speeds, step: 0.05)
                        .accessibilityLabel("Speed")
                }
                Button {
                    if speaker.isPreviewing {
                        speaker.stop()
                    } else {
                        speaker.preview(ReplySpeech.voice(for: AVSpeechSynthesisVoice.currentLanguageCode()))
                    }
                } label: {
                    Label(speaker.isPreviewing ? "Stop" : "Preview", systemImage: speaker.isPreviewing ? "stop.fill" : "play.fill")
                }
            } footer: {
                Text("Kept on this device, as its voices are not the web app's.")
            }
        }
        .navigationTitle("Read aloud")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            voiceName = ReadAloudSettings.voice(for: AVSpeechSynthesisVoice.currentLanguageCode())?.name ?? "Automatic"
        }
        .onDisappear {
            if speaker.isPreviewing { speaker.stop() }
        }
    }
}

/// The device's voices for the languages replies are likely in, one
/// section per language, each with its own choice. Picking one plays a
/// sample in it.
private struct ReadAloudVoicesView: View {
    private struct VoiceGroup: Identifiable {
        /// The language, as "en".
        let id: String
        let title: String
        let voices: [AVSpeechSynthesisVoice]
    }

    @State private var chosen = ReadAloudSettings.voiceIDs
    @State private var groups: [VoiceGroup] = []

    var body: some View {
        List {
            ForEach(groups) { group in
                Section {
                    // A chosen voice since removed from the device reads as Automatic.
                    let automatic = !group.voices.contains { $0.identifier == chosen[group.id] }
                    row("Automatic", detail: nil, selected: automatic) {
                        choose(nil, for: group.id)
                    }
                    ForEach(group.voices, id: \.identifier) { voice in
                        row(voice.name, detail: Self.detail(of: voice), selected: chosen[group.id] == voice.identifier) {
                            choose(voice, for: group.id)
                        }
                    }
                } header: {
                    Text(group.title)
                } footer: {
                    if group.id == groups.first?.id {
                        Text("A reply is read in the voice chosen for its language. More voices can be downloaded in the Settings app, under Accessibility › Spoken Content › Voices.")
                    }
                }
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { groups = Self.groups(including: Array(chosen.keys)) }
        .onDisappear {
            if ReplySpeaker.shared.isPreviewing { ReplySpeaker.shared.stop() }
        }
    }

    private func row(_ name: String, detail: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                        .foregroundStyle(Theme.foreground)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ voice: AVSpeechSynthesisVoice?, for language: String) {
        chosen[language] = voice?.identifier
        ReadAloudSettings.voiceIDs = chosen
        ReplySpeaker.shared.preview(ReplySpeech.voice(for: language))
    }

    /// Its region and, when better than the default, its quality.
    private static func detail(of voice: AVSpeechSynthesisVoice) -> String? {
        let region = Locale(identifier: voice.language).region.flatMap { Locale.current.localizedString(forRegionCode: $0.identifier) }
        let quality: String? = switch voice.quality {
        case .premium: "Premium"
        case .enhanced: "Enhanced"
        default: nil
        }
        let parts = [region, quality].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The device's languages, English, and any language a voice was chosen
    /// for, in that order. Within each, the device's own regions come first,
    /// then the better voices.
    private static func groups(including chosenLanguages: [String]) -> [VoiceGroup] {
        var languages: [String] = []
        for code in Locale.preferredLanguages + ["en"] + chosenLanguages.sorted() {
            let language = ReplySpeech.base(code)
            if !language.isEmpty, !languages.contains(language) { languages.append(language) }
        }
        let preferred = Set(Locale.preferredLanguages)
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
        return languages.compactMap { language in
            let matching = voices.filter { ReplySpeech.base($0.language) == language }.sorted {
                let left = (preferred.contains($0.language) ? 0 : 1, $0.language, -$0.quality.rawValue, $0.name)
                let right = (preferred.contains($1.language) ? 0 : 1, $1.language, -$1.quality.rawValue, $1.name)
                return left < right
            }
            guard !matching.isEmpty else { return nil }
            let title = Locale.current.localizedString(forLanguageCode: language)?.localizedCapitalized ?? language
            return VoiceGroup(id: language, title: title, voices: matching)
        }
    }
}
