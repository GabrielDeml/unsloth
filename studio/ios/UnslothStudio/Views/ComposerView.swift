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

    @State private var attachmentsByChat = ComposerAttachmentsByChat()
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var showPrompts = false
    /// The "Improve writing" request in progress, if any.
    @State private var rewriting: RunningRewrite?
    /// The "Describe your change" alert, with what is typed in it.
    @State private var describingChange = false
    @State private var describedChange = ""

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var chat: ChatStore { app.chat }

    /// The open chat's attachments, or while a sent message is edited, that
    /// message's.
    private var attachments: ComposerAttachments {
        if let editing { return attachmentsByChat.attachments(editing: editing) }
        return attachmentsByChat.attachments(for: chat.currentThreadID)
    }

    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var canSubmit: Bool {
        guard chat.canSend, chat.hasModel, rewriting == nil else { return false }
        return attachments.isReadyToSend && (hasText || !attachments.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if chat.showsToolCallsPaused {
                ToolCallsPausedRow()
            }
            if let queued = chat.queuedFollowUp {
                QueuedFollowUpRow(text: queued, onTakeBack: takeBackFollowUp, onRemove: { chat.discardFollowUp() })
            }
            if editing != nil {
                HStack(spacing: 8) {
                    Image(systemName: "pencil")
                        .accessibilityHidden(true)
                    Text("Editing message")
                    Spacer()
                    Button(action: endEditing) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // Laid out as 28 by 28; taps land on all 44 points.
                    .padding(-8)
                    .accessibilityLabel("Cancel editing")
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.mutedForeground)
                .padding(.leading, 6)
            }
            if let rewriting {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("\(rewriting.verb)…")
                    Spacer()
                    Button("Cancel", action: cancelRewrite)
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.primary)
                        .frame(minHeight: 28)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.mutedForeground)
                .padding(.horizontal, 6)
            }
            if editing == nil, let link = attachments.transcriptLink(in: text) {
                TranscriptOfferRow(
                    state: attachments.transcript,
                    onAttach: { attachments.attachTranscript(link, chat: chat) },
                    onDismiss: { attachments.dismissTranscript(link) }
                )
            }
            if !attachments.isEmpty || attachments.imageImports > 0 {
                ComposerAttachmentStrip(attachments: attachments)
            }
            let skills = skillSuggestions
            if !skills.isEmpty {
                SkillSuggestionRow(
                    skills: skills,
                    // Over the keyboard in landscape or at accessibility sizes, names only.
                    showsDescriptions: verticalSizeClass != .compact && !dynamicTypeSize.isAccessibilitySize,
                    onPick: mentionSkill
                )
            }

            TextField("Ask anything", text: $text, axis: .vertical)
                // In landscape the keyboard leaves room for a few lines only.
                .lineLimit(1...(verticalSizeClass == .compact ? 3 : (dynamicTypeSize.isAccessibilitySize ? 4 : 7)))
                .font(.body)
                .foregroundStyle(Theme.foreground)
                .focused(focused)
                .disabled(rewriting != nil)
                .onKeyPress(keys: [.return], phases: [.down, .repeat], action: handleKey)
                .padding(.horizontal, 6)
                .padding(.top, 4)

            HStack(spacing: 8) {
                Menu {
                    attachMenu
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 36, height: 36)
                        .foregroundStyle(Theme.iconForeground)
                        .background(Theme.secondary, in: Circle())
                }
                .menuOrder(.fixed)
                .accessibilityLabel("Attach")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if chat.showsToolsMenu {
                            ComposerToolsMenu()
                        }
                        reasoningControls
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)

                if editing == nil, rewriting == nil, chat.canQueueFollowUp, hasText {
                    Button(action: queueFollowUp) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .frame(width: 36, height: 36)
                            .foregroundStyle(Theme.iconForeground)
                            .background(Theme.secondary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Queue message")
                    .accessibilityHint("Sends it when the reply ends")
                }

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
        .onDrop(of: [.item], isTargeted: nil) { attachments.addDropped($0, chat: chat) }
        .photosPicker(
            isPresented: $showPhotos, selection: $pickerItems, maxSelectionCount: nil,
            matching: .images, preferredItemEncoding: .current
        )
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): attachments.addFiles(urls, chat: chat)
            case .failure: chat.banner = "Couldn't open that file. Try choosing it again."
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { attachments.addImages([$0], chat: chat) }
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showPrompts) {
            SavedPromptsSheet(onPick: insertPrompt)
        }
        .alert("Describe your change", isPresented: $describingChange) {
            TextField("e.g. Translate into English, politely", text: $describedChange)
            Button("Cancel", role: .cancel) {}
            Button("Rewrite") {
                let instruction = describedChange.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !instruction.isEmpty else { return }
                rewriteDraft(instruction: instruction, verb: "Rewriting")
            }
        }
        .presentsOverChat(showPhotos || showFiles || showCamera || showPrompts || describingChange)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            attachments.addPhotos(items, chat: chat)
            pickerItems = []
        }
        .onChange(of: chat.canAttachImages) { _, allowed in
            if !allowed { discardImages() }
        }
        .onChange(of: chat.currentThreadID) { _, _ in
            cancelRewrite()
            // The model may have changed while another chat was open.
            if !chat.canAttachImages { discardImages() }
        }
        .onChange(of: editing?.id) { _, id in
            cancelRewrite()
            attachmentsByChat.endEdits(except: id)
        }
        .onDisappear(perform: cancelRewrite)
        .onChange(of: chat.followUpStep, initial: true) { _, step in
            handleFollowUp(step)
        }
        .onChange(of: chat.studioToolsOn) { _, on in
            // Switching a tool on is when a pause on the server starts to matter.
            if on { Task { await chat.refreshToolCallsPaused() } }
        }
        .onChange(of: UsableSkill.mentionQuery(in: text) == "") { _, fresh in
            // A fresh "@" reads the list again, as the web app does, so a
            // skill made since is offered.
            if fresh, chat.canSearchWeb { Task { await chat.refreshSkills() } }
        }
    }

    /// Drops the images picked for the draft or the edit once the model
    /// can't read them. An edited message's own images stay: sending is
    /// refused, with the reason, until they are removed.
    private func discardImages() {
        attachmentsByChat.attachments(for: chat.currentThreadID).discardImages()
        if let editing { attachmentsByChat.attachments(editing: editing).discardImages() }
    }

    /// Images for vision models only; documents and prompts work with any model.
    @ViewBuilder
    private var attachMenu: some View {
        if chat.canAttachImages {
            Button("Photo library", systemImage: "photo.on.rectangle") { showPhotos = true }
            if CameraPicker.isAvailable {
                Button("Take photo", systemImage: "camera") { showCamera = true }
            }
        }
        Button("Choose files", systemImage: "folder") { showFiles = true }
        // Always offered: nothing tells the app when another app beside it
        // (Split View, Stage Manager) copies an image.
        if chat.canAttachImages {
            Button("Paste image", systemImage: "doc.on.clipboard") { pasteImages() }
        }
        Divider()
        Button("Saved prompts", systemImage: "text.bubble") { showPrompts = true }
        if hasText, chat.canRewriteDraft {
            Menu {
                ForEach(DraftRewriteOption.builtIn) { option in
                    Button {
                        rewriteDraft(instruction: option.instruction, verb: option.verb)
                    } label: {
                        // A menu row draws a second Text as its hint only
                        // when the two sit directly in the button's label.
                        Image(systemName: option.systemImage)
                        Text(option.name)
                        Text(option.hint)
                    }
                }
                Button("Describe your change…", systemImage: "text.cursor") {
                    describedChange = ""
                    describingChange = true
                }
            } label: {
                Label("Improve writing", systemImage: "wand.and.stars")
            }
            .disabled(rewriting != nil)
        }
    }

    /// Rewrites the draft, or the sent message being edited, with the
    /// selected model. The result goes in only if nothing else changed the
    /// field, the chat or the edit meanwhile; the notice offers to undo it.
    private func rewriteDraft(instruction: String, verb: String) {
        guard rewriting == nil, hasText, chat.canRewriteDraft else { return }
        let before = text
        let threadID = chat.currentThreadID
        let editingID = editing?.id
        let session = chat.session
        let id = UUID()
        let task = Task {
            defer { if rewriting?.id == id { rewriting = nil } }
            do {
                let after = try await chat.rewriteDraft(before, instruction: instruction)
                guard !Task.isCancelled, chat.session == session, chat.currentThreadID == threadID,
                      editing?.id == editingID, text == before else { return }
                text = after
                let notice = ChatStore.draftRewrittenNotice
                chat.draftRewriteUndo = DraftRewriteUndo(
                    threadID: threadID, editingID: editingID, before: before, notice: notice
                )
                chat.noticeText = notice
                chat.banner = notice
                Haptics.success()
            } catch {
                guard !Task.isCancelled, chat.session == session else { return }
                chat.report(error, prefix: "Couldn't rewrite the prompt. ")
            }
        }
        rewriting = RunningRewrite(id: id, verb: verb, task: task)
    }

    private func cancelRewrite() {
        rewriting?.task.cancel()
        rewriting = nil
    }

    /// Checking for an image does not read the clipboard, so iOS asks for
    /// paste permission only when there is one to paste.
    private func pasteImages() {
        let pasted = UIPasteboard.general.hasImages ? UIPasteboard.general.images ?? [] : []
        if pasted.isEmpty {
            chat.banner = "There's no image on the clipboard to paste."
        } else {
            attachments.addImages(pasted, chat: chat)
        }
    }

    /// Adds a saved prompt at the end of the draft, on its own paragraph.
    private func insertPrompt(_ prompt: String) {
        if text.isEmpty {
            text = prompt
        } else {
            let trailingBreaks = text.reversed().prefix { $0 == "\n" }.count
            text += String(repeating: "\n", count: max(0, 2 - trailingBreaks)) + prompt
        }
        focused.wrappedValue = true
    }

    /// The skills the @mention being typed at the end of the draft could name.
    private var skillSuggestions: [UsableSkill] {
        guard let query = UsableSkill.mentionQuery(in: text) else { return [] }
        let skills = chat.mentionableSkills
        return skills.isEmpty ? [] : UsableSkill.suggestions(skills, query: query)
    }

    /// Completes the mention being typed with `skill`'s name.
    private func mentionSkill(_ skill: UsableSkill) {
        guard let query = UsableSkill.mentionQuery(in: text) else { return }
        // The "@" is just before the query.
        text = text[..<text.index(before: query.startIndex)] + "@\(skill.name) "
        focused.wrappedValue = true
    }

    @ViewBuilder
    private var reasoningControls: some View {
        if let controls = chat.reasoningControls {
            // Saved with the open chat, or for new chats when none is open.
            let thinking = chat.thinkingEnabled
            if controls.showsToggle {
                ToggleChip(title: "Think", systemImage: "lightbulb", isOn: thinking) {
                    chat.setThinking(!thinking)
                }
            }
            if !controls.levels.isEmpty, thinking || controls.alwaysOn {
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
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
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
                if let chosen = chat.chosenReasoningEffort, controls.levels.contains(chosen) {
                    return chosen
                }
                if let preferred = controls.defaultLevel, controls.levels.contains(preferred) {
                    return preferred
                }
                return controls.levels.first ?? ""
            },
            set: { chat.setReasoningEffort($0) }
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
        if let original = editing {
            // Deleted, or on a version of the chat that is no longer shown.
            guard chat.messages.contains(where: { $0.id == original.id }) else {
                chat.banner = "That message is no longer in this chat."
                endEditing()
                return
            }
            let edit = attachments.edit(of: original)
            guard chat.resend(editing: original, text: text, parts: edit.parts, attachments: edit.attachments) else { return }
            Haptics.tap()
            endEditing()
            return
        }
        // Sending a new chat's first message opens that chat, so these are
        // the attachments to clear.
        let sent = attachments
        guard chat.send(text: text, images: sent.images, documents: sent.readyDocuments) else { return }
        Haptics.tap()
        text = ""
        sent.discardAll()
    }

    /// Leaves editing and brings back the chat's unsent draft, which the
    /// edit had replaced in the field; the draft's attachments were never
    /// touched.
    private func endEditing() {
        editing = nil
        text = chat.drafts.text(for: chat.currentThreadID)
    }

    /// Queues the field's text to go out when the reply ends; attachments
    /// stay for the next message.
    private func queueFollowUp() {
        guard editing == nil, rewriting == nil, chat.queueFollowUp(text) else { return }
        Haptics.tap()
        text = ""
    }

    private func takeBackFollowUp() {
        chat.returnFollowUp()
        showDraft()
        focused.wrappedValue = true
    }

    /// A follow-up that is due goes out; one put back joins the draft.
    private func handleFollowUp(_ step: FollowUpStep?) {
        switch step {
        case .send?:
            if !chat.sendFollowUp() { showDraft() }
        case .putBack?:
            chat.returnFollowUp()
            showDraft()
        case nil:
            break
        }
    }

    /// The field shows the chat's draft, unless it holds a sent message
    /// being edited; that draft comes back when editing ends.
    private func showDraft() {
        guard editing == nil else { return }
        text = chat.drafts.text(for: chat.currentThreadID)
    }

    /// Return from a hardware keyboard, following the account's send
    /// preference; the on-screen keyboard sends no key presses, so typing
    /// there is unchanged. Tool approvals are never answered from the
    /// keyboard: the card may not be on screen.
    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard chat.sendShortcut.sends(modifiers: press.modifiers, draft: text) else { return .ignored }
        // A held key sends once. Return never stops a running reply; it
        // queues the message instead.
        guard press.phase == .down else { return .handled }
        if chat.isGenerating { queueFollowUp() } else { primaryAction() }
        // The field lets go of the keyboard once Return is handled;
        // take it back so the next message can be typed straight away.
        let focus = focused
        Task { @MainActor in focus.wrappedValue = true }
        return .handled
    }
}

private struct RunningRewrite {
    let id: UUID
    let verb: String
    let task: Task<Void, Never>
}

/// Skills matching the @mention being typed, above the field; tapping one
/// completes the mention.
private struct SkillSuggestionRow: View {
    let skills: [UsableSkill]
    let showsDescriptions: Bool
    let onPick: (UsableSkill) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(skills, id: \.name) { skill in
                    Button {
                        onPick(skill)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("@\(skill.name)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Theme.foreground)
                            if showsDescriptions, !skill.description.isEmpty {
                                Text(skill.description)
                                    .font(.caption)
                                    .foregroundStyle(Theme.mutedForeground)
                            }
                        }
                        .lineLimit(1)
                        .frame(maxWidth: 220, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(minHeight: 36)
                        .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Mentions this skill")
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

/// A pill toggle in the composer's control row (Think).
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
                .frame(minHeight: 36)
                .foregroundStyle(isOn ? Theme.primary : Theme.iconForeground)
                .background(isOn ? Theme.primary.opacity(0.14) : Theme.secondary, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}
