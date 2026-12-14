// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The model list's models on this device: Apple Intelligence, where the
/// system and the device can run it.
struct OnDeviceModelSection: View {
    @Environment(AppModel.self) private var app

    let needle: String
    let onChosen: (CloudModel) -> Void

    private var chat: ChatStore { app.chat }

    static func shows(matching needle: String) -> Bool {
        !models(matching: needle).isEmpty
    }

    private static func models(matching needle: String) -> [CloudModel] {
        [OnDeviceModels.apple].compactMap { $0 }.filter {
            needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle)
                || OnDeviceModels.place.localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        Section {
            ForEach(Self.models(matching: needle), id: \.id) { model in
                row(model)
            }
        } header: {
            Text(OnDeviceModels.place)
        } footer: {
            Text("Replies are written on this \(OnDeviceModels.deviceName) and saved to your chats on the server. Tools, web search, photos, memory and thinking aren't available with it.")
        }
    }

    private func row(_ model: CloudModel) -> some View {
        let availability = AppleOnDeviceEngine.availability
        let isAvailable = availability == .available
        let isActive = chat.cloudModel?.id == model.id
        let note = isAvailable
            ? model.contextWindow.map { "\($0.formatted(.number.notation(.compactName).precision(.fractionLength(0)))) context" }
            : OnDeviceModels.availabilityNote(availability)
        return Button {
            onChosen(model)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.title)
                        .font(.body)
                        .foregroundStyle(isAvailable ? Theme.foreground : Theme.mutedForeground)
                        .lineLimit(2)
                    if let note {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
                Spacer(minLength: 8)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chat.loadProgress != nil || isActive || !isAvailable)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
