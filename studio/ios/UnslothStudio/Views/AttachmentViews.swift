// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

// MARK: - Composer

/// The row of images and documents waiting in the composer, each removable.
/// Tapping one shows what will be sent, as a sent one does.
struct ComposerAttachmentStrip: View {
    let attachments: ComposerAttachments
    @State private var viewedImage: PendingImage?
    @State private var shownDocument: MessageAttachment?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if attachments.imageImports > 0 {
                    ProgressView()
                        .frame(width: 64, height: 64)
                        .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel("Adding images")
                }
                ForEach(attachments.kept) { item in
                    keptView(item)
                        .overlay(alignment: .topTrailing) {
                            RemoveBadge(label: "Remove \(keptName(item))") { attachments.remove(keptID: item.id) }
                        }
                }
                ForEach(attachments.images) { item in
                    Button { viewedImage = item } label: {
                        Image(uiImage: item.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Image")
                    .accessibilityHint("Opens the image full screen")
                    .overlay(alignment: .topTrailing) {
                        RemoveBadge(label: "Remove image") { attachments.remove(imageID: item.id) }
                    }
                }
                ForEach(attachments.documents) { document in
                    documentChip(document)
                        .frame(minHeight: 64)
                        .overlay(alignment: .topTrailing) {
                            RemoveBadge(label: "Remove \(document.name)") {
                                attachments.remove(documentID: document.id)
                            }
                        }
                }
            }
            .padding(.top, 6)
            .padding(.trailing, 6)
        }
        .fullScreenCover(item: $viewedImage) { MessageImageViewer(source: $0.dataURL) }
        .sheet(item: $shownDocument) { DocumentTextSheet(attachment: $0) }
        .presentsOverChat(viewedImage != nil || shownDocument != nil)
    }

    /// A read document opens the text that will be sent.
    @ViewBuilder
    private func documentChip(_ document: PendingDocument) -> some View {
        let chip = DocumentChip(name: document.name, detail: detail(document), state: chipState(document))
        if let sent = document.attachment, sent.text != nil {
            Button { shownDocument = sent } label: { chip }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the text that will be sent")
        } else {
            chip
        }
    }

    /// An edited message's own image or document, as sent. One the phone
    /// cannot show stays as a fixed chip, written back unchanged.
    @ViewBuilder
    private func keptView(_ item: ComposerAttachments.KeptItem) -> some View {
        if let source = item.imageSource {
            MessageImage(source: source, side: 64)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel("Image")
        } else if case .attachment(let attachment) = item {
            if attachment.videoClipData != nil {
                DocumentChip(name: attachment.name, detail: DocumentChip.videoDetail(attachment), state: .video)
                    .frame(minHeight: 64)
            } else {
                DocumentChip(
                    name: attachment.name,
                    detail: attachment.audioClipData != nil ? "Audio" : DocumentText.kind(name: attachment.name, storedText: attachment.text),
                    state: attachment.audioClipData != nil ? .audio : attachment.text == nil ? .fixed : .ready
                )
                .frame(minHeight: 64)
            }
        }
    }

    private func keptName(_ item: ComposerAttachments.KeptItem) -> String {
        if item.imageSource == nil, case .attachment(let attachment) = item { return attachment.name }
        return "image"
    }

    private func detail(_ document: PendingDocument) -> String {
        switch document.state {
        case .reading: return "Reading…"
        case .ready: return document.kind
        case .failed(let reason): return reason
        case .audio: return "Audio"
        case .video(let video): return DocumentChip.videoDetail(video)
        }
    }

    private func chipState(_ document: PendingDocument) -> DocumentChip.State {
        switch document.state {
        case .reading: return .reading
        case .ready: return .ready
        case .failed: return .failed
        case .audio: return .audio
        case .video: return .video
        }
    }
}

private struct RemoveBadge: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 18))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.65))
        }
        .offset(x: 6, y: -6)
        .accessibilityLabel(label)
    }
}

/// A document's name and type, in the composer or in a sent message.
struct DocumentChip: View {
    /// `fixed`: kept as it was sent, without text the phone can show.
    enum State { case reading, ready, failed, fixed, audio, video }

    let name: String
    let detail: String
    var state: State = .ready

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(state == .failed ? Theme.destructive.opacity(0.14) : Theme.primary.opacity(0.14))
                switch state {
                case .reading:
                    ProgressView().controlSize(.small)
                case .ready:
                    Image(systemName: "doc.text")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.primary)
                case .failed:
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.destructive)
                case .fixed:
                    Image(systemName: "paperclip")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.primary)
                case .audio:
                    Image(systemName: "waveform")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.primary)
                case .video:
                    Image(systemName: "film")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.primary)
                }
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(state == .failed ? Theme.destructive : Theme.mutedForeground)
                    .lineLimit(1)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 230, alignment: .leading)
        .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// "Video · 12.3 MB", from the size of what is stored.
    static func videoDetail(_ attachment: MessageAttachment) -> String {
        "Video · " + Int64(attachment.videoClipBytes).formatted(.byteCount(style: .file))
    }
}

/// Offers to attach the transcript of a YouTube video linked in the draft.
struct TranscriptOfferRow: View {
    let state: ComposerAttachments.TranscriptState?
    let onAttach: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "play.rectangle")
                .foregroundStyle(Theme.mutedForeground)
            switch state {
            case .fetching?:
                Text("Fetching the transcript…")
                    .foregroundStyle(Theme.mutedForeground)
                Spacer(minLength: 4)
                ProgressView().controlSize(.small)
            case .failed(_, let message)?:
                Text(message)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(2)
                Spacer(minLength: 4)
                dismissButton
            case nil:
                Button(action: onAttach) {
                    Text("Attach transcript")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 28)
                        .foregroundStyle(Theme.primary)
                        .background(Theme.primary.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 4)
                dismissButton
            }
        }
        .font(.footnote)
        .padding(.leading, 6)
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.mutedForeground)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
    }
}

// MARK: - Sent messages

/// Documents in a sent message. Tapping one shows the text that was sent,
/// or plays an audio clip, as the web app does.
struct SentDocumentsView: View {
    let attachments: [MessageAttachment]
    let messageID: String
    @State private var shown: MessageAttachment?
    /// Clips the player could not read.
    @State private var unplayable = Set<String>()

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips }
            VStack(alignment: .trailing, spacing: 6) { chips }
        }
        .sheet(item: $shown) { attachment in
            DocumentTextSheet(attachment: attachment, messageID: messageID)
        }
        .presentsOverChat(shown != nil)
        .onDisappear {
            for attachment in attachments { ReplyAudioPlayer.shared.stop(attachment.id) }
        }
    }

    private var chips: some View {
        ForEach(attachments) { attachment in
            let clip = attachment.audioClipData
            let isVideo = clip == nil && attachment.videoClipData != nil
            Button {
                if let clip {
                    if !ReplyAudioPlayer.shared.toggle(attachment.id, source: "data:\(attachment.contentType);base64,\(clip)", title: attachment.name) {
                        unplayable.insert(attachment.id)
                    }
                } else if attachment.text != nil {
                    shown = attachment
                }
            } label: {
                if isVideo {
                    DocumentChip(name: attachment.name, detail: DocumentChip.videoDetail(attachment), state: .video)
                } else {
                    DocumentChip(
                        name: attachment.name,
                        detail: clip == nil ? DocumentText.kind(name: attachment.name, storedText: attachment.text) : clipDetail(attachment),
                        state: clip == nil ? .ready : .audio
                    )
                }
            }
            .buttonStyle(.plain)
            .disabled(attachment.text == nil && clip == nil)
        }
    }

    private func clipDetail(_ attachment: MessageAttachment) -> String {
        let player = ReplyAudioPlayer.shared
        if unplayable.contains(attachment.id) { return "Can't be played here" }
        return player.clipID == attachment.id && player.isPlaying ? "Playing" : "Audio"
    }
}

/// The text a document contributed to the message, read-only. For a sent
/// message it also shares the document and starts a chat about it.
struct DocumentTextSheet: View {
    let attachment: MessageAttachment
    /// The sent message, for the server's copy of the file; nil in the composer.
    var messageID: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var startingChat: Task<Void, Never>?

    /// Long documents are cut for display; the full text was still sent.
    private static let displayLimit = 60_000

    private var preview: (text: String, clipped: Bool) {
        let body = DocumentText.body(of: attachment.text ?? "")
        // UTF-8 length is free to read; it bounds the character count from above.
        guard body.utf8.count > Self.displayLimit else { return (body, false) }
        let head = String(body.prefix(Self.displayLimit))
        return (head, head.utf8.count < body.utf8.count)
    }

    var body: some View {
        let preview = preview
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(preview.text)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(Theme.foreground)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if preview.clipped {
                        Text("Only the start of this document is shown here. The model gets all of it.")
                            .font(.footnote)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle(attachment.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if let file {
                    ToolbarItemGroup(placement: .bottomBar) {
                        ShareLink(item: file, preview: SharePreview(attachment.name)) {
                            Label(attachment.original == nil ? "Share text" : "Share original", systemImage: "square.and.arrow.up")
                                .labelStyle(.titleAndIcon)
                        }
                        Spacer()
                        if startingChat != nil {
                            ProgressView()
                        } else {
                            Button { chatAbout(file) } label: {
                                Label("Chat about this", systemImage: "text.bubble")
                                    .labelStyle(.titleAndIcon)
                            }
                        }
                    }
                }
            }
            .onDisappear { startingChat?.cancel() }
        }
    }

    /// The server's copy of a sent document, or its text when the server
    /// kept no original, as the web app offers it.
    private var file: SentDocumentFile? {
        guard let messageID, attachment.original != nil || attachment.text != nil else { return nil }
        let path = attachment.original == nil ? nil
            : "/api/chat/attachments/\(ChatStore.pathComponent(messageID))/\(ChatStore.pathComponent(attachment.id))/file"
        let session = app.chat.session
        return SentDocumentFile(path: path, name: attachment.name, text: attachment.text, api: app.chat.api) { error in
            fail(error, session: session)
        }
    }

    /// Opens a new chat with the document in its composer, as a file opened
    /// in the app is added.
    private func chatAbout(_ file: SentDocumentFile) {
        let session = app.chat.session
        startingChat = Task {
            defer { startingChat = nil }
            do {
                let url = try await file.write()
                guard !Task.isCancelled, app.chat.session == session else { return }
                dismiss()
                app.chat.newChat()
                app.openedFiles.append(url)
            } catch {
                fail(error, session: session)
            }
        }
    }

    /// Closes the sheet so the chat's banner shows the failure.
    private func fail(_ error: Error, session: UUID) {
        guard !(error is CancellationError), app.chat.session == session else { return }
        dismiss()
        if case APIError.server(404, _) = error {
            app.chat.banner = "This file is no longer stored on the server."
        } else {
            app.chat.report(error, prefix: "Couldn't download \(attachment.name). ")
        }
    }
}

/// A sent document for the share sheet or a new chat, downloaded only when
/// asked for.
struct SentDocumentFile: Transferable {
    /// The server's file route; nil shares the stored text instead.
    let path: String?
    let name: String
    let text: String?
    let api: APIClient
    let onFailure: @MainActor (Error) -> Void

    private static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("SentDocuments", isDirectory: true)
    /// Files an earlier run shared or attached, removed once per launch
    /// before the first new one is written.
    private static let clearedLeftovers: Void = {
        try? FileManager.default.removeItem(at: folder)
    }()

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            do {
                return SentTransferredFile(try await item.write())
            } catch {
                await item.onFailure(error)
                throw error
            }
        }
    }

    /// Writes the file into a folder of its own, under its own name, so the
    /// share sheet and the composer show that name.
    func write() async throws -> URL {
        let fileName = (name as NSString).lastPathComponent
        let base = (fileName as NSString).deletingPathExtension
        let textName = (base.isEmpty ? "Attachment" : base) + ".txt"
        let file: (name: String, data: Data)
        if let path {
            let (data, contentType) = try await api.download(path, timeout: 120)
            // An original the server no longer has comes back as its text.
            file = contentType?.hasPrefix("text/") == true || base.isEmpty ? (textName, data) : (fileName, data)
        } else {
            file = (textName, Data(DocumentText.body(of: text ?? "").utf8))
        }
        try Task.checkCancellation()
        _ = Self.clearedLeftovers
        let target = Self.folder
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(file.name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try file.data.write(to: target, options: .atomic)
        return target
    }
}

// MARK: - Camera

/// The system camera, for a photo to attach.
struct CameraPicker: UIViewControllerRepresentable {
    let onPhoto: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var parent: CameraPicker

        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage { parent.onPhoto(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
