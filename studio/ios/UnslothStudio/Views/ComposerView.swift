// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import PhotosUI
import SwiftUI

/// The message composer: the web UI's rounded "composer surface" with the
/// input on top and a row of controls underneath.
struct ComposerView: View {
    @Environment(AppModel.self) private var app

    @Binding var text: String
    /// The sent message being rewritten, if any.
    @Binding var editing: ChatMessage?
    var focused: FocusState<Bool>.Binding

    @State private var images: [PendingImage] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    /// Photos still being read from the library; Send waits for them.
    @State private var importsInFlight = 0
    @State private var importTask: Task<Void, Never>?

    private var chat: ChatStore { app.chat }

    private var canSubmit: Bool {
        chat.canSend && chat.hasModel && importsInFlight == 0
            && !(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if editing != nil {
                HStack(spacing: 8) {
                    Image(systemName: "pencil")
                    Text("Editing message")
                    Spacer()
                    Button {
                        editing = nil
                        text = ""
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel editing")
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.mutedForeground)
                .padding(.leading, 6)
            }
            if !images.isEmpty || importsInFlight > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if importsInFlight > 0 {
                            ProgressView()
                                .frame(width: 64, height: 64)
                                .background(
                                    Theme.secondary,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                                .accessibilityLabel("Adding photos")
                        }
                        ForEach(images) { item in
                            Image(uiImage: item.image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(alignment: .topTrailing) {
                                    Button {
                                        images.removeAll { $0.id == item.id }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 18))
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.65))
                                    }
                                    .offset(x: 6, y: -6)
                                    .accessibilityLabel("Remove image")
                                }
                        }
                    }
                    .padding(.top, 6)
                    .padding(.trailing, 6)
                }
            }

            TextField("Ask anything", text: $text, axis: .vertical)
                .lineLimit(1...7)
                .font(.body)
                .foregroundStyle(Theme.foreground)
                .focused(focused)
                .padding(.horizontal, 6)
                .padding(.top, 4)

            HStack(spacing: 8) {
                if chat.canAttachImages, editing == nil {
                    PhotosPicker(
                        selection: $pickerItems,
                        maxSelectionCount: 4,
                        matching: .images
                    ) {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .medium))
                            .frame(width: 36, height: 36)
                            .foregroundStyle(Theme.iconForeground)
                            .background(Theme.secondary, in: Circle())
                    }
                    .accessibilityLabel("Attach image")
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if chat.canSearchWeb {
                            ToggleChip(
                                title: "Search",
                                systemImage: "globe",
                                isOn: chat.settings.webSearchEnabled
                            ) {
                                chat.settings.webSearchEnabled.toggle()
                            }
                        }
                        reasoningControls
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)

                Button(action: primaryAction) {
                    Image(systemName: chat.isGenerating ? "stop.fill" : "arrow.up")
                        .font(.system(size: chat.isGenerating ? 13 : 16, weight: .bold))
                        .frame(width: 36, height: 36)
                        .foregroundStyle(Theme.background)
                        .background(
                            Theme.foreground.opacity(chat.isGenerating || canSubmit ? 1 : 0.25),
                            in: Circle()
                        )
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .disabled(!chat.isGenerating && !canSubmit)
                .accessibilityLabel(chat.isGenerating ? "Stop" : "Send")
            }
        }
        .padding(10)
        .background(Theme.composer, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Theme.border.opacity(0.9), lineWidth: 0.5)
        )
        .compositingGroup()
        .shadow(color: .black.opacity(0.10), radius: 8, x: 0, y: 2)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            importTask = Task { await importPhotos(items) }
        }
        .onChange(of: chat.canAttachImages) { _, allowed in
            if !allowed { discardImages() }
        }
        .onChange(of: editing?.id) { _, id in
            // An edit keeps the original message's attachments, not new ones.
            if id != nil { discardImages() }
        }
    }

    @ViewBuilder
    private var reasoningControls: some View {
        if let controls = chat.reasoningControls {
            let settings = chat.settings
            if controls.showsToggle {
                ToggleChip(title: "Think", systemImage: "lightbulb", isOn: settings.reasoningEnabled) {
                    settings.reasoningEnabled.toggle()
                }
            }
            if !controls.levels.isEmpty, settings.reasoningEnabled || controls.alwaysOn {
                Menu {
                    Picker("Effort", selection: effortBinding(controls)) {
                        ForEach(controls.levels, id: \.self) { level in
                            Text(level.capitalized).tag(level)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(effortBinding(controls).wrappedValue.capitalized)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .foregroundStyle(Theme.iconForeground)
                    .background(Theme.secondary, in: Capsule())
                }
                .accessibilityLabel("Reasoning effort")
            }
        }
    }

    private func effortBinding(_ controls: ReasoningControls) -> Binding<String> {
        Binding(
            get: {
                if let chosen = chat.settings.reasoningEffort, controls.levels.contains(chosen) {
                    return chosen
                }
                if let preferred = controls.defaultLevel, controls.levels.contains(preferred) {
                    return preferred
                }
                return controls.levels.first ?? ""
            },
            set: { chat.settings.reasoningEffort = $0 }
        )
    }

    private func primaryAction() {
        if chat.isGenerating {
            chat.stop()
            Haptics.tap()
            return
        }
        guard canSubmit else { return }
        // The draft is cleared only once the store has taken the message.
        let accepted: Bool
        if let original = editing {
            accepted = chat.resend(editing: original, text: text)
        } else {
            accepted = chat.send(text: text, images: images)
        }
        guard accepted else { return }
        Haptics.tap()
        text = ""
        editing = nil
        discardImages()
    }

    private func discardImages() {
        importTask?.cancel()
        importTask = nil
        importsInFlight = 0
        images = []
        pickerItems = []
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        importsInFlight += 1
        var loaded: [PendingImage] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let pending = PendingImage(image: image) else { continue }
            loaded.append(pending)
        }
        // Cancelled means the composer was cleared while photos were loading.
        guard !Task.isCancelled else { return }
        importsInFlight = max(0, importsInFlight - 1)
        images = Array((images + loaded).prefix(4))
        pickerItems = []
        if loaded.count < items.count {
            let missing = items.count - loaded.count
            chat.banner = missing == 1 ? "One photo couldn't be added." : "\(missing) photos couldn't be added."
        }
    }
}

/// A pill toggle in the composer's control row (Search, Think).
private struct ToggleChip: View {
    let title: String
    let systemImage: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button {
            action()
            Haptics.tap()
        } label: {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .foregroundStyle(isOn ? Theme.primary : Theme.iconForeground)
                .background(isOn ? Theme.primary.opacity(0.14) : Theme.secondary, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}
