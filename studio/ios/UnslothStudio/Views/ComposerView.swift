// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import PhotosUI
import SwiftUI

/// The message composer: the web UI's rounded "composer surface" with the
/// input on top and a row of controls underneath.
struct ComposerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openChatSettings) private var openChatSettings

    @Binding var text: String
    /// The sent message being rewritten, if any.
    @Binding var editing: ChatMessage?
    var focused: FocusState<Bool>.Binding

    @State private var attachmentsByChat = ComposerAttachmentsByChat()
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var videoItem: PhotosPickerItem?
    @State private var showVideos = false
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var showPrompts = false
    @State private var showRecorder = false
    /// The room the message's other clips leave for a recording.
    @State private var recordingRoom = 0
    /// The "Improve writing" request in progress, if any.
    @State private var rewriting: RunningRewrite?
    /// The "Describe your change" alert, with what is typed in it.
    @State private var describingChange = false
    @State private var describedChange = ""
    /// The field's `TextSelection`, which iOS 17 lacks, so skill
    /// suggestions can follow the caret.
    @State private var fieldSelection: Any?
    /// The text the field last showed itself. Text set from elsewhere (a
    /// draft, a sent message, a rewrite) leaves the selection behind until
    /// the field reports again, even where its positions still fit.
    @State private var fieldText = ""
    /// The field is a few lines tall, so the full-height editor is offered.
    @State private var fieldIsTall = false
    @State private var showEditor = false
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 22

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
        // A picture's change is written out, as in the web app.
        if editing == nil, chat.imageEdit != nil { return attachments.isReadyToSend && hasText }
        return attachments.isReadyToSend && (hasText || !attachments.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if chat.showsToolCallsPaused {
                ToolCallsPausedRow()
            }
            if let queued = chat.queuedFollowUp {
                QueuedFollowUpRow(
                    text: queued.summary, onTakeBack: takeBackFollowUp,
                    onSteer: chat.canSteerFollowUp ? steerFollowUp : nil, onRemove: { chat.discardFollowUp() }
                )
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
            if editing == nil, chat.imageEdit != nil {
                ImageEditRow { chat.imageEdit = nil }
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
            if let link = attachments.transcriptLink(in: text) {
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

            field
                // In landscape the keyboard leaves room for a few lines only.
                .lineLimit(1...(verticalSizeClass == .compact ? 3 : (dynamicTypeSize.isAccessibilitySize ? 4 : 7)))
                .font(.body)
                .foregroundStyle(Theme.foreground)
                .focused(focused)
                .disabled(rewriting != nil)
                .onKeyPress(keys: [.return], phases: [.down, .repeat], action: handleKey)
                .onGeometryChange(for: Bool.self) { [threshold = lineHeight * 2.5] in
                    $0.size.height > threshold
                } action: { fieldIsTall = $0 }
                .padding(.trailing, showsExpand ? 30 : 0)
                .overlay(alignment: .topTrailing) {
                    if showsExpand { expandButton }
                }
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

                if editing == nil, rewriting == nil, chat.imageEdit == nil, chat.canQueueFollowUp,
                   hasText || !attachments.isEmpty {
                    Button(action: queueFollowUp) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .frame(width: 36, height: 36)
                            .foregroundStyle(Theme.iconForeground)
                            .background(Theme.secondary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    // Waits, as Send does, for photos and files still being read.
                    .disabled(!attachments.isReadyToSend)
                    .accessibilityLabel(chat.followUps.steers ? "Steer response" : "Queue message")
                    .accessibilityHint(chat.followUps.steers ? "Stops the reply and sends this next" : "Sends it when the reply ends")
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
        .photosPicker(isPresented: $showVideos, selection: $videoItem, matching: .videos, preferredItemEncoding: .current)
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
            SavedPromptsSheet(draft: text, onPick: insertPrompt)
        }
        .sheet(isPresented: $showEditor) {
            ComposerEditorSheet(text: $text, attachments: attachments)
        }
        .sheet(isPresented: $showRecorder) {
            AudioClipSheet(maxBytes: recordingRoom) { clip, name in
                attachments.addAudio(clip, name: name, contentType: "audio/wav", chat: chat)
            }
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
        .presentsOverChat(
            showPhotos || showFiles || showCamera || showPrompts || describingChange || showRecorder || showEditor
                || showVideos
        )
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            attachments.addPhotos(items, chat: chat)
            pickerItems = []
        }
        .onChange(of: videoItem) { _, item in
            guard let item else { return }
            attachments.addVideo(item, chat: chat)
            videoItem = nil
        }
        .onChange(of: chat.canAttachImages) { _, allowed in
            if !allowed { discardImages() }
        }
        .onChange(of: chat.currentThreadID) { _, _ in
            cancelRewrite()
            // The model may have changed while another chat was open.
            if !chat.canAttachImages { discardImages() }
            // A recording belongs to the chat it was started in, as in the web app.
            if showRecorder {
                showRecorder = false
                chat.banner = "Recording discarded because the chat changed."
            }
        }
        .onChange(of: editing?.id) { _, id in
            cancelRewrite()
            attachmentsByChat.endEdits(except: id)
        }
        .onDisappear(perform: cancelRewrite)
        .onChange(of: chat.followUpStep, initial: true) { _, step in
            handleFollowUp(step)
        }
        // Files opened in the app ("Open in Unsloth") are added as picked ones are.
        .onChange(of: app.openedFiles, initial: true) { _, urls in
            guard !urls.isEmpty else { return }
            app.openedFiles = []
            attachments.addFiles(urls, chat: chat)
        }
        .onChange(of: app.composerDraftReloads) { _, _ in showDraft() }
        .onChange(of: chat.studioToolsOn) { _, on in
            // Switching a tool on is when a pause on the server starts to matter.
            if on { Task { await chat.refreshToolCallsPaused() } }
        }
        .onChange(of: UsableSkill.mentionQuery(in: text, at: caret) == "") { _, fresh in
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
        // As in the web app, only a loaded model that takes audio gets clips.
        if chat.canAttachAudio {
            Button("Record audio", systemImage: "waveform", action: recordAudio)
        }
        // Only a model that reads video, one video per message.
        if chat.canAttachVideo {
            Button("Choose video", systemImage: "film", action: chooseVideo)
        }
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

    private func chooseVideo() {
        if attachments.hasVideo {
            chat.banner = "Only one video can be attached per message."
        } else {
            showVideos = true
        }
    }

    /// Opens the recorder with the room the message's other clips leave,
    /// unless there is none.
    private func recordAudio() {
        let clips = attachments.audioClips
        if let error = chat.audioAddError(attached: clips, bytes: AudioClip.minRecordingBytes) {
            chat.banner = error
            return
        }
        recordingRoom = AudioClip.maxBytes - clips.reduce(0) { $0 + $1.audioClipBytes }
        showRecorder = true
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

    private var showsExpand: Bool { fieldIsTall && rewriting == nil }

    private var expandButton: some View {
        Button { showEditor = true } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.mutedForeground)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 6, y: -4)
        .accessibilityLabel("Expand message field")
    }

    @ViewBuilder
    private var field: some View {
        if #available(iOS 18.0, *) {
            TextField(
                "Ask anything",
                text: Binding(get: { text }, set: { text = $0; fieldText = $0 }),
                selection: selection, axis: .vertical
            )
        } else {
            TextField("Ask anything", text: $text, axis: .vertical)
        }
    }

    /// The field's selection, left out while it belongs to other text (the
    /// text was replaced and the field has not reported since).
    @available(iOS 18.0, *)
    private var selection: Binding<TextSelection?> {
        Binding(
            get: {
                guard text == fieldText, let selection = fieldSelection as? TextSelection,
                      case .selection(let range) = selection.indices,
                      isCharacterBoundary(range.lowerBound), isCharacterBoundary(range.upperBound) else { return nil }
                return selection
            },
            set: {
                fieldSelection = $0
                fieldText = text
            }
        )
    }

    private func isCharacterBoundary(_ index: String.Index) -> Bool {
        index <= text.endIndex && String.Index(index, within: text) != nil
    }

    /// Where the selection starts, as the web app reads the caret; the end
    /// of the draft where the field does not report it (iOS 17).
    private var caret: String.Index {
        if #available(iOS 18.0, *), let selection = selection.wrappedValue,
           case .selection(let range) = selection.indices {
            return range.lowerBound
        }
        return text.endIndex
    }

    /// The skills the @mention being typed at the caret could name.
    private var skillSuggestions: [UsableSkill] {
        guard let query = UsableSkill.mentionQuery(in: text, at: caret) else { return [] }
        let skills = chat.mentionableSkills
        return skills.isEmpty ? [] : UsableSkill.suggestions(skills, query: query)
    }

    /// Completes the mention being typed with `skill`'s name, leaving the
    /// caret after it.
    private func mentionSkill(_ skill: UsableSkill) {
        guard let query = UsableSkill.mentionQuery(in: text, at: caret) else { return }
        // The "@" is just before the query.
        let mention = String(text[..<text.index(before: query.startIndex)]) + "@\(skill.name) "
        var after = text[UsableSkill.mentionEnd(in: text, after: query)...]
        if after.first == " " { after = after.dropFirst() }
        text = mention + after
        if #available(iOS 18.0, *) {
            fieldSelection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: mention.count))
            fieldText = text
        }
        focused.wrappedValue = true
    }

    @ViewBuilder
    private var reasoningControls: some View {
        // Saved with the open chat, or for new chats when none is open.
        if let controls = chat.reasoningControls, let choice = chat.openChatThinking {
            if controls.levels.isEmpty {
                if controls.showsToggle {
                    ToggleChip(title: "Think", systemImage: "lightbulb", isOn: choice.on) {
                        chat.setThinking(!choice.on)
                    }
                } else {
                    // The model always thinks: nothing to switch, but it shows.
                    Label("Thinking", systemImage: "lightbulb")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .foregroundStyle(Theme.primary)
                        .background(Theme.primary.opacity(0.14), in: Capsule())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Thinking always on")
                }
            } else {
                let label = ThinkingPicker.label(choice, chat: chat)
                Menu {
                    ThinkingPicker(chat: chat)
                    if chat.preservesThinking != nil {
                        Divider()
                        Toggle("Preserve thinking", isOn: Binding(
                            get: { chat.preservesThinking ?? false },
                            set: { on in Task { await chat.setPreserveThinking(on) } }
                        ))
                    }
                    // The other settings for this chat and model are one tap away.
                    if let openChatSettings {
                        Divider()
                        Button {
                            openChatSettings()
                        } label: {
                            Label("Chat settings", systemImage: "gearshape")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "lightbulb")
                        Text(label)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .foregroundStyle(choice.on ? Theme.primary : Theme.iconForeground)
                    .background(choice.on ? Theme.primary.opacity(0.14) : Theme.secondary, in: Capsule())
                }
                .accessibilityLabel("Thinking")
                .accessibilityValue(label)
            }
        }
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
        let accepted = chat.imageEdit != nil
            ? chat.sendImageEdit(text, images: sent.images, documents: sent.readyDocuments)
            : chat.send(text: text, images: sent.images, documents: sent.readyDocuments)
        guard accepted else { return }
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

    /// Queues the field's text, with the photos and files once they are
    /// read, to go out when the reply ends, or next if the account steers.
    private func queueFollowUp() {
        // A picture's change goes out with the picture, not queued without it.
        guard editing == nil, rewriting == nil, chat.imageEdit == nil else { return }
        let queued = attachments
        guard queued.isReadyToSend,
              chat.queueFollowUp(text, images: queued.images, documents: queued.documents) else { return }
        Haptics.tap()
        text = ""
        queued.discardAll()
    }

    private func steerFollowUp() {
        chat.steerFollowUp()
        Haptics.tap()
    }

    private func takeBackFollowUp() {
        putBack(chat.returnFollowUp())
        focused.wrappedValue = true
    }

    /// A follow-up that is due goes out; one put back joins the draft.
    private func handleFollowUp(_ step: FollowUpStep?) {
        switch step {
        case .send?:
            chat.sendFollowUp()
        case .putBack?:
            putBack(chat.returnFollowUp())
        case nil:
            break
        }
    }

    /// Shows the draft a follow-up joined, and puts its attachments back in
    /// front of the chat's own. Its photos are let go once the model can't
    /// read them, as the draft's are.
    private func putBack(_ followUp: FollowUpQueue.Entry?) {
        if let followUp {
            attachmentsByChat.attachments(for: chat.currentThreadID).restore(
                images: chat.canAttachImages ? followUp.images : [], documents: followUp.documents
            )
        }
        showDraft()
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
        // A held key sends once. Return never just stops a running reply;
        // it queues the message, or steers with it if the account does.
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
