// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import LlamaKit
import SwiftUI

/// The model list's models on this device: Apple Intelligence, where the
/// system and the device can run it, and the GGUF models this build can
/// download and run.
struct OnDeviceModelSection: View {
    @Environment(AppModel.self) private var app
    @State private var confirming: Confirmation?

    let needle: String
    let onChosen: (CloudModel) -> Void

    private enum Confirmation: Equatable {
        case download(String), delete(String)
    }

    private var chat: ChatStore { app.chat }
    private var library: OnDeviceLibrary { .shared }

    static func shows(matching needle: String) -> Bool {
        !models(matching: needle).isEmpty || !llamaModels(matching: needle).isEmpty
    }

    private static func models(matching needle: String) -> [CloudModel] {
        [OnDeviceModels.apple].compactMap { $0 }.filter { matches($0.title, needle) }
    }

    private static func llamaModels(matching needle: String) -> [LlamaModel] {
        guard Llama.isAvailable else { return [] }
        return LlamaCatalog.models.filter { matches($0.name, needle) }
    }

    private static func matches(_ title: String, _ needle: String) -> Bool {
        needle.isEmpty || title.localizedCaseInsensitiveContains(needle)
            || OnDeviceModels.place.localizedCaseInsensitiveContains(needle)
    }

    var body: some View {
        let downloadable = Self.llamaModels(matching: needle)
        Section {
            ForEach(Self.models(matching: needle), id: \.id) { model in
                appleRow(model)
            }
            ForEach(downloadable) { model in
                llamaRow(model)
            }
        } header: {
            Text(OnDeviceModels.place)
        } footer: {
            let device = OnDeviceModels.deviceName
            if downloadable.isEmpty {
                Text("Replies are written on this \(device) and saved to your chats on the server. Tools, web search, photos, memory and thinking aren't available with it.")
            } else {
                Text("Replies are written on this \(device) and saved to your chats on the server. Tools, web search, photos and memory aren't available with these models. Downloads come from Hugging Face and stay on this \(device) until you delete them.")
            }
        }
    }

    // MARK: Apple Intelligence

    private func appleRow(_ model: CloudModel) -> some View {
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

    // MARK: Downloaded models

    private func llamaRow(_ model: LlamaModel) -> some View {
        let state = library.state(model)
        let fits = library.fits(model)
        let isActive = state == .downloaded && chat.cloudModel?.id == model.id
        let isAvailable: Bool
        switch state {
        case .downloaded: isAvailable = fits
        case .notDownloaded, .failed: isAvailable = fits && !library.isDownloading
        case .downloading, .checking: isAvailable = false
        }
        let muted = !fits && (state == .downloaded || state == .notDownloaded)
        let caption = caption(model, state: state, fits: fits)
        return HStack(spacing: 12) {
            Button {
                if state == .downloaded {
                    onChosen(OnDeviceModels.llama(model))
                } else {
                    confirming = .download(model.id)
                }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.name)
                            .font(.body)
                            .foregroundStyle(muted ? Theme.mutedForeground : Theme.foreground)
                            .lineLimit(2)
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                        if case .downloading(let fraction) = state {
                            ProgressView(value: fraction ?? 0)
                                .accessibilityHidden(true)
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
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.name)
            .accessibilityValue(caption)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)

            if case .downloading = state {
                Button {
                    library.cancelDownload(model)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Theme.mutedForeground)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cancel download")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if state == .downloaded {
                // Not the destructive role, which takes the row away before the question is answered.
                Button {
                    confirming = .delete(model.id)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .tint(Theme.destructive)
            }
        }
        .contextMenu {
            if state == .downloaded {
                Button("Delete", systemImage: "trash", role: .destructive) { confirming = .delete(model.id) }
            }
        }
        .alert(
            "Download \(model.name)?",
            isPresented: presenting(.download(model.id))
        ) {
            Button("Download") {
                Haptics.tap()
                library.download(model)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(model.size) from Hugging Face. It stays on this \(OnDeviceModels.deviceName) until you delete it.")
        }
        .alert(
            "Delete \(model.name) from this \(OnDeviceModels.deviceName)?",
            isPresented: presenting(.delete(model.id))
        ) {
            Button("Delete", role: .destructive) { library.delete(model) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This frees \(model.size). Your chats stay on the server, and you can download it again.")
        }
    }

    private func caption(_ model: LlamaModel, state: OnDeviceLibrary.State, fits: Bool) -> String {
        let tooBig = "Needs more memory than this \(OnDeviceModels.deviceName) has"
        switch state {
        case .notDownloaded:
            return fits ? "\(model.size) download" : "\(model.size) · \(tooBig)"
        case .downloading(let fraction?):
            return "Downloading… \(Int(fraction * 100))% of \(model.size)"
        case .downloading(nil):
            return "Downloading…"
        case .checking:
            return "Checking the download…"
        case .downloaded:
            let context = LlamaOnDeviceEngine.contextTokens
                .formatted(.number.notation(.compactName).precision(.fractionLength(0)))
            return fits ? "\(context) context · \(model.size)" : tooBig
        case .failed(let reason):
            return reason
        }
    }

    private func presenting(_ confirmation: Confirmation) -> Binding<Bool> {
        Binding(
            get: { confirming == confirmation },
            set: { if !$0, confirming == confirmation { confirming = nil } }
        )
    }
}
