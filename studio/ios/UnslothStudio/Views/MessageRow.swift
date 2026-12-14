// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import ImageIO
import SwiftUI
import UIKit

/// One turn in the transcript. `Equatable` so streaming updates to the last
/// reply do not re-render the rest of the conversation.
struct MessageRow: View, Equatable {
    let message: ChatMessage
    let isLast: Bool
    let canRegenerate: Bool
    var onRegenerate: () -> Void = {}
    var onEdit: (() -> Void)?

    static func == (lhs: MessageRow, rhs: MessageRow) -> Bool {
        lhs.message == rhs.message && lhs.isLast == rhs.isLast && lhs.canRegenerate == rhs.canRegenerate
    }

    var body: some View {
        switch message.role {
        case .user:
            UserMessageView(message: message, onEdit: onEdit, onRetry: isLast && canRegenerate ? onRegenerate : nil)
        case .assistant, .system:
            AssistantMessageView(
                message: message,
                isLast: isLast,
                canRegenerate: canRegenerate,
                onRegenerate: onRegenerate
            )
        }
    }
}

// MARK: - User

private struct UserMessageView: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    var onEdit: (() -> Void)?
    /// Set on a question that ends the chat without a reply.
    var onRetry: (() -> Void)?

    /// How many messages a delete would remove, while it waits for confirmation.
    @State private var pendingDeleteCount: Int?
    /// What a rewind to this message would change, while it waits for confirmation.
    @State private var rewindPreview: FileRewind?
    @State private var selectingText = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let images = message.imageSources
            if !images.isEmpty {
                // Rows of three, so any number of images fits a phone's width.
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(Array(stride(from: 0, to: images.count, by: 3)), id: \.self) { start in
                        HStack(spacing: 6) {
                            ForEach(start..<min(start + 3, images.count), id: \.self) { index in
                                let side: CGFloat = images.count == 1 ? 200 : 96
                                MessageImage(source: images[index], side: side)
                                    .frame(width: side, height: side)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .accessibilityLabel("Your image")
                            }
                        }
                    }
                }
                .contextMenu { messageMenu }
            }
            let documents = message.attachments.filter { !$0.isImage }
            if !documents.isEmpty {
                SentDocumentsView(attachments: documents, messageID: message.id)
                    .contextMenu { messageMenu }
            }
            if !message.text.isEmpty {
                Text(message.text)
                    .font(.body)
                    .foregroundStyle(Theme.foreground)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .textDirection(TextDirection.of(message.text))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityLabel("You: \(message.text)")
                    .contextMenu { messageMenu }
            }
            VersionPicker(messageID: message.id)
                .padding(.trailing, -6)
                .padding(.top, -4)
            if let onRetry {
                Button(action: onRetry) {
                    Label("Try again", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.mutedForeground)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Answers this message again")
            }
        }
        // Before the row is widened, so iPad's popover points at the message.
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding(get: { pendingDeleteCount != nil }, set: { if !$0 { pendingDeleteCount = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task { await app.chat.deleteMessage(message) }
            }
        } message: {
            Text("Messages that came after stay in the chat.")
        }
        .presentsOverChat(pendingDeleteCount != nil)
        .alert(
            "Rewind files to this message?",
            isPresented: Binding(get: { rewindPreview != nil }, set: { if !$0 { rewindPreview = nil } }),
            presenting: rewindPreview
        ) { preview in
            Button("Rewind", role: .destructive) {
                Task { await app.chat.rewindFiles(preview, threadID: message.threadID) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { preview in
            Text(preview.summary)
        }
        .presentsOverChat(rewindPreview != nil)
        .sheet(isPresented: $selectingText) { SelectTextSheet(text: message.text) }
        .presentsOverChat(selectingText)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 56)
    }

    /// The same menu on the text, the photos and the files, so a message
    /// with only a photo or a file has one too.
    @ViewBuilder private var messageMenu: some View {
        if !message.createdAtIsEstimated {
            Section {
                Button {} label: { Text(Self.sentLabel(message.createdAt)) }
                    .disabled(true)
                    .accessibilityLabel("Sent \(Self.sentLabel(message.createdAt))")
            }
        }
        if !message.text.isEmpty {
            Button {
                UIPasteboard.general.string = message.text
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            Button { selectingText = true } label: { Label("Select text", systemImage: "text.cursor") }
        }
        if let onEdit {
            Button(action: onEdit) {
                Label("Edit", systemImage: "pencil")
            }
        }
        ForkFromHereButton(message: message)
        if app.chat.canRewindFiles(to: message) {
            Button {
                let chat = app.chat
                Task { rewindPreview = await chat.previewRewind(to: message) }
            } label: {
                Label("Rewind files to here", systemImage: "arrow.uturn.backward")
            }
            .disabled(app.chat.replyingThreadIDs.contains(message.threadID))
        }
        if app.chat.canDeleteMessages {
            Button(role: .destructive) {
                let count = app.chat.idsRemovedByDeleting(message).count
                if count > 1 {
                    pendingDeleteCount = count
                } else {
                    Task { await app.chat.deleteMessage(message) }
                }
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    /// When the message was sent, in the web app's words: "Today, 4:45 PM",
    /// "Yesterday, 9:12 PM", then the date, with the year only when it differs.
    private static func sentLabel(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "Today, \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday, \(time)" }
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
    }

    private var deleteTitle: String {
        let replies = (pendingDeleteCount ?? 2) - 1
        return replies == 1 ? "Delete this message and its reply?" : "Delete this message and its \(replies) replies?"
    }
}

/// Decodes `data:` URLs locally and loads remote images lazily. Tapping
/// opens the image full screen.
struct MessageImage: View {
    let source: String
    /// The side of the square the image fills, in points.
    let side: CGFloat

    @Environment(\.displayScale) private var displayScale
    @Environment(\.replyPictureGallery) private var gallery
    @State private var decoded: (key: String, image: UIImage?)?
    @State private var viewing = false

    var body: some View {
        CroppedBox(side: side) {
            content
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            if let gallery {
                gallery(ReplyPicture(source: .address(source), name: "Image"))
            } else {
                viewing = true
            }
        }
        .inReplyGallery(gallery == nil ? nil : ReplyPicture(source: .address(source), name: "Image"))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the image full screen")
        .fullScreenCover(isPresented: $viewing) {
            MessageImageViewer(source: source)
        }
        .presentsOverChat(viewing)
    }

    @ViewBuilder private var content: some View {
        if source.hasPrefix("data:") {
            let key = cacheKey
            Group {
                if let image = Self.cache.object(forKey: key as NSString)
                    ?? (decoded?.key == key ? decoded?.image : nil) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if decoded?.key == key {
                    placeholder
                } else {
                    Theme.secondary
                }
            }
            .task(id: key) {
                guard Self.cache.object(forKey: key as NSString) == nil else { return }
                let source = source
                let pixels = side * displayScale
                let image = await Task.detached(priority: .userInitiated) {
                    Self.thumbnail(of: source, fillingPixels: pixels)
                }.value
                if let image, let cgImage = image.cgImage {
                    Self.cache.setObject(image, forKey: key as NSString, cost: cgImage.bytesPerRow * cgImage.height)
                }
                decoded = (key, image)
            }
        } else if let url = URL(string: source), url.scheme?.hasPrefix("http") == true {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Theme.secondary
                }
            }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        Theme.secondary.overlay(Image(systemName: "photo").foregroundStyle(Theme.mutedForeground))
    }

    /// Cheap to build from a data URL megabytes long: its UTF-8 length is
    /// stored, and only its end is read.
    private var cacheKey: String {
        "\(source.utf8.count)-\(source.suffix(48))-\(Int(side * displayScale))"
    }

    /// Thumbnails only, so a few large photos cannot fill memory.
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    /// Decodes a `data:` URL at the size it is shown, not at full resolution:
    /// big enough that its shorter side fills `pixels`.
    private nonisolated static func thumbnail(of source: String, fillingPixels pixels: CGFloat) -> UIImage? {
        guard let comma = source.firstIndex(of: ","),
              let data = Data(base64Encoded: String(source[source.index(after: comma)...])),
              let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        var longest = pixels
        if width > 0, height > 0 {
            let aspect = CGFloat(max(width, height)) / CGFloat(min(width, height))
            longest = min(pixels * aspect, CGFloat(max(width, height)))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(longest.rounded(.up))),
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: thumbnail)
    }
}

/// As big as the image looks once the caller's frame crops it: the space
/// offered, and where a side is left open the image's own length, at most
/// `side`. A filled image spills past its frame, and only what shows should
/// take taps.
private struct CroppedBox: Layout {
    let side: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let natural = subviews.reduce(CGSize.zero) { size, subview in
            let fits = subview.sizeThatFits(proposal)
            return CGSize(width: max(size.width, fits.width), height: max(size.height, fits.height))
        }
        return CGSize(
            width: proposal.width ?? min(natural.width, side),
            height: proposal.height ?? min(natural.height, side)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: proposal)
        }
    }
}

/// A message's image at full size, decoded off the main thread, in the
/// zoomable viewer.
struct MessageImageViewer: View {
    let source: String

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        if let image {
            ToolImageViewer(image: image, name: "Image")
        } else {
            NavigationStack {
                Group {
                    if failed {
                        ContentUnavailableView("Couldn't open the image", systemImage: "photo")
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        let loaded = await Self.fullImage(source)
        image = loaded
        failed = loaded == nil
    }

    /// The image `source` names at full size, decoded off the main thread.
    static func fullImage(_ source: String) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let data: Data?
            if source.hasPrefix("data:") {
                data = source.firstIndex(of: ",").flatMap {
                    Data(base64Encoded: String(source[source.index(after: $0)...]), options: .ignoreUnknownCharacters)
                }
            } else if let url = URL(string: source), url.scheme?.hasPrefix("http") == true {
                data = try? await URLSession.shared.data(from: url).0
            } else {
                data = nil
            }
            guard let data, let image = UIImage(data: data) else { return nil }
            return image.preparingForDisplay() ?? image
        }.value
    }
}

// MARK: - Assistant

private struct AssistantMessageView: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    let isLast: Bool
    let canRegenerate: Bool
    let onRegenerate: () -> Void

    @State private var copied = false
    @State private var showsDetails = false
    @State private var selectingText = false
    @State private var editing = false

    private var hasAnswer: Bool {
        !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A tool call is running or waiting for approval, so the model is not
    /// thinking right now.
    private var hasOpenToolCall: Bool {
        message.parts.contains {
            if case .toolCall(let call) = $0 { return call.result == nil }
            return false
        }
    }

    /// The answer as Copy and Share take it: no picture tokens and no
    /// spoken audio.
    private var shownText: String {
        ToolEnvelope.removingImageTokens(from: AudioPlayerTag.removing(from: message.text))
    }

    /// The same for Select text, which keeps to what is shown: a character
    /// reply without its speaker's name in front.
    private var selectableText: String {
        ToolEnvelope.removingImageTokens(from: AudioPlayerTag.removing(
            from: message.displayText(speaker: app.chat.speakerName(of: message))
        ))
    }

    var body: some View {
        let blocks = Self.thinkingBlocks(in: message.parts)
        let toolRuns = Self.toolCallRuns(in: message.parts)
        let speaker = app.chat.speakerName(of: message)
        VStack(alignment: .leading, spacing: 12) {
            if let speaker {
                Text(speaker)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                    .padding(.bottom, -6)
            }
            // One block of thinking is shown above the reply; several, from
            // rounds of tool calls, each where it happened.
            if blocks.count <= 1, !message.reasoning.isEmpty {
                ReasoningView(
                    text: message.reasoning,
                    isThinking: message.isStreaming && !hasOpenToolCall
                        && blocks.first?.end == message.parts.count,
                    seconds: message.stats?.reasoningSeconds
                )
            }

            ForEach(Array(message.parts.enumerated()), id: \.offset) { offset, part in
                switch part {
                case .text(let part):
                    let text = speaker.map { ChatMessage.strippingSpeakerPrefix(part, name: $0) } ?? part
                    if let pieces = AudioPlayerTag.pieces(of: text) {
                        ForEach(Array(pieces.enumerated()), id: \.offset) { index, piece in
                            switch piece {
                            case .text(let markdown):
                                replyText(markdown)
                            case .audio(let source):
                                ReplyAudioView(clipID: "\(message.id)#\(offset)#\(index)", source: source)
                            }
                        }
                    } else {
                        replyText(text)
                    }
                case .toolCall(let call):
                    if let run = toolRuns.first(where: { $0.contains(offset) }) {
                        if run.lowerBound == offset {
                            ToolCallGroup(
                                calls: run.compactMap { index in
                                    if case .toolCall(let call) = message.parts[index] { return call }
                                    return nil
                                },
                                isStreaming: message.isStreaming,
                                threadID: message.threadID,
                                endsReply: run.upperBound == message.parts.count
                            )
                        }
                    } else {
                        ToolCallCard(call: call, isStreaming: message.isStreaming, threadID: message.threadID)
                    }
                case .image(let source):
                    MessageImage(source: source, side: 280)
                        .frame(maxWidth: 280, maxHeight: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                case .file(let name):
                    Label(name, systemImage: "doc")
                        .font(.subheadline)
                        .foregroundStyle(Theme.mutedForeground)
                case .reasoning:
                    if blocks.count > 1, let number = blocks.firstIndex(where: { $0.start == offset }) {
                        ReasoningView(
                            text: blocks[number].text,
                            isThinking: message.isStreaming && blocks[number].end == message.parts.count
                                && !hasOpenToolCall,
                            seconds: seconds(ofThinkingBlock: number, of: blocks.count)
                        )
                    }
                }
            }

            if !message.isStreaming {
                let sources = message.sources
                if !sources.isEmpty {
                    SourcesRow(sources: sources)
                }
            }

            if message.isStreaming {
                if let activity = message.activity {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text(activity)
                            .font(.subheadline)
                            .foregroundStyle(Theme.mutedForeground)
                            .lineLimit(2)
                    }
                } else if message.isEmpty {
                    TypingIndicator()
                }
                // Where the finished reply's speed will be.
                if let rate = message.liveTokensPerSecond {
                    Text(String(format: "%.1f tok/s", rate))
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.iconForeground)
                        .accessibilityLabel(String(format: "%.1f tokens per second", rate))
                }
            }

            if let error = message.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.destructive)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.destructive.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            } else if !message.isStreaming, let note = endNote {
                Label {
                    Text(note)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                        .accessibilityHidden(true)
                }
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
            }

            if isLast, !message.isStreaming, ChatStore.continuationText(of: message) != nil {
                ContinueReplyButton(message: message)
            }

            if !message.isStreaming, hasAnswer || message.errorText != nil || message.incompleteReason != nil
                || app.chat.versionPositions[message.id] != nil {
                actions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .replyPictureGallery()
        // Names the speaker when VoiceOver moves into the reply; its text,
        // cards and buttons stay separate elements inside.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reply")
        .sheet(isPresented: $showsDetails) {
            ResponseDetailsSheet(message: message)
        }
        .presentsOverChat(showsDetails)
        .sheet(isPresented: $selectingText) { SelectTextSheet(text: selectableText) }
        .presentsOverChat(selectingText)
        .sheet(isPresented: $editing) { EditReplySheet(message: message) }
        .presentsOverChat(editing)
    }

    private func replyText(_ text: String) -> some View {
        MarkdownView(text: text, isStreaming: message.isStreaming)
            .foregroundStyle(Theme.foreground)
            .replyImages(of: message)
    }

    /// A run of reasoning parts: one block of thinking, as the web app
    /// counts them.
    private struct ThinkingBlock {
        /// The parts it spans.
        var start: Int
        var end: Int
        var texts: [String]

        var text: String { texts.joined(separator: "\n\n") }
    }

    private static func thinkingBlocks(in parts: [MessagePart]) -> [ThinkingBlock] {
        var blocks: [ThinkingBlock] = []
        for (index, part) in parts.enumerated() {
            guard case .reasoning(let text) = part else { continue }
            if let last = blocks.last, last.end == index {
                blocks[blocks.count - 1].end = index + 1
                blocks[blocks.count - 1].texts.append(text)
            } else {
                blocks.append(ThinkingBlock(start: index, end: index + 1, texts: [text]))
            }
        }
        return blocks
    }

    /// Runs of two or more tool calls in a row that fold into a group, as the
    /// web app folds them. A run with a call that shows its own output (code,
    /// a canvas, pictures, files) is left open, call by call.
    private static func toolCallRuns(in parts: [MessagePart]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start: Int?
        for index in 0...parts.count {
            if index < parts.count, case .toolCall = parts[index] {
                if start == nil { start = index }
                continue
            }
            guard let first = start else { continue }
            start = nil
            let run = first..<index
            let foldable = run.allSatisfy { index in
                guard case .toolCall(let call) = parts[index] else { return false }
                return !call.holdsOwnOutput
            }
            if run.count > 1, foldable { runs.append(run) }
        }
        return runs
    }

    /// The saved time of one block. A reply saved with only a total has it
    /// on its last block, as the web app reads it.
    private func seconds(ofThinkingBlock number: Int, of count: Int) -> Double? {
        guard let stats = message.stats else { return nil }
        if stats.reasoningDurations.isEmpty { return number == count - 1 ? stats.reasoningSeconds : nil }
        guard number < stats.reasoningDurations.count, let seconds = stats.reasoningDurations[number],
              seconds >= 0 else { return nil }
        return seconds
    }

    private var actions: some View {
        HStack(spacing: 2) {
            VersionPicker(messageID: message.id)
            let shownText = shownText
            let hasText = hasAnswer && !shownText.allSatisfy(\.isWhitespace)
            if hasText {
                ActionButton(systemImage: copied ? "checkmark" : "doc.on.doc", label: "Copy") {
                    UIPasteboard.general.string = shownText
                    Haptics.tap()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        copied = false
                    }
                }
                ShareLink(item: shownText) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .padding(.horizontal, -1)
                .padding(.vertical, -5)
                .foregroundStyle(Theme.iconForeground)
                .accessibilityLabel("Share")
            }
            if isLast && canRegenerate {
                ActionButton(systemImage: "arrow.clockwise", label: "Regenerate", action: onRegenerate)
            }
            if ReplySpeaker.shared.isReading(message) {
                StopReadingButton()
            }
            moreMenu(hasText: hasText)
            if let badge = statsBadge {
                Button {
                    showsDetails = true
                } label: {
                    Text(badge)
                        .font(.caption.monospaced())
                        .padding(.leading, 6)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -5)
                .foregroundStyle(Theme.iconForeground)
                .accessibilityLabel("Response details")
                .accessibilityValue(badge)
            }
            // The web app's opt-in response model badge.
            if app.chat.showsResponseModel, let model = message.responseModelName(models: app.chat.models) {
                Text(model)
                    .font(.caption)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 6)
                    .accessibilityLabel("Model: \(model)")
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, -8)
        .padding(.top, -4)
    }

    private func moreMenu(hasText: Bool) -> some View {
        Menu {
            if hasText {
                ReadAloudMenuItem(message: message)
                Button {
                    selectingText = true
                } label: {
                    Label("Select text", systemImage: "text.cursor")
                }
            }
            if app.chat.canEditReply(message) {
                Button {
                    editing = true
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .disabled(app.chat.replyEditIsBlocked(message))
            }
            if !isLast, canRegenerate, message.role == .assistant {
                Button {
                    app.chat.regenerate(reply: message)
                } label: {
                    Label("Regenerate", systemImage: "arrow.clockwise")
                }
            }
            // A question with audio is heard again and answered afresh, so
            // the web app does not continue its reply.
            if isLast, app.chat.canSend, app.chat.hasModel,
               app.chat.messages.last(where: { $0.role == .user })?.audioClips.isEmpty != false,
               ChatStore.continuationText(of: message, finished: true) != nil {
                Button {
                    app.chat.continueReply(message)
                    Haptics.tap()
                } label: {
                    Label("Continue response", systemImage: "arrow.forward")
                }
            }
            ForkFromHereButton(message: message)
            if message.role == .assistant, !message.isStreaming, app.chat.projectID(ofThread: message.threadID) != nil {
                Button {
                    Task { await app.chat.saveReplyToProjectSources(message) }
                } label: {
                    Label("Save to project sources", systemImage: "folder.badge.plus")
                }
            }
            Button {
                showsDetails = true
            } label: {
                Label("Details", systemImage: "info.circle")
            }
            if app.chat.canDeleteMessages {
                Button(role: .destructive) {
                    Task { await app.chat.deleteMessage(message) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .padding(.horizontal, -1)
        .padding(.vertical, -5)
        .foregroundStyle(Theme.iconForeground)
        .accessibilityLabel("More")
    }

    /// An interrupted reply that Continue cannot pick up (it used tools, say)
    /// also says what to do, in the web app's words.
    private var endNote: String? {
        guard let note = Self.endNote(message.incompleteReason) else { return nil }
        guard message.incompleteReason == "interrupted", message.researchRunID == nil,
              !isLast || ChatStore.continuationText(of: message) == nil else { return note }
        return note + ". The partial answer is kept. Use Regenerate to try again."
    }

    /// How a reply that ended early ended, in the web app's words.
    private static func endNote(_ reason: String?) -> String? {
        switch reason {
        case "cancelled": return "Response stopped"
        case "interrupted": return "Response interrupted"
        case "length": return "Response hit the max tokens limit"
        case "context_window": return "Response filled the model's context window"
        case "empty": return "The model returned an empty response"
        case "quote_cut": return "This response may have ended early"
        default: return nil
        }
    }

    private var statsBadge: String? {
        guard let stats = message.stats else { return nil }
        if let rate = stats.tokensPerSecond, rate.isFinite, rate > 0 {
            return String(format: "%.1f tok/s", rate)
        }
        return nil
    }
}

private struct ActionButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        // Laid out as 34 by 34; taps also land in the gaps
        // between the buttons and 5 points above and below.
        .padding(.horizontal, -1)
        .padding(.vertical, -5)
        .foregroundStyle(Theme.iconForeground)
        .accessibilityLabel(label)
    }
}

// MARK: - Reasoning

private struct ReasoningView: View {
    let text: String
    let isThinking: Bool
    let seconds: Double?

    @State private var expanded = false
    @State private var copied = false

    private var title: String {
        if isThinking { return "Thinking" }
        guard let seconds, seconds >= 1 else { return "Thought for a moment" }
        if seconds < 60 { return "Thought for \(Int(seconds.rounded()))s" }
        return "Thought for \(Int(seconds) / 60)m \(Int(seconds) % 60)s"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb")
                        .font(.footnote.weight(.medium))
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.subheadline.weight(.medium))
                    if isThinking {
                        ProgressView()
                            .controlSize(.mini)
                            .padding(.leading, 2)
                            .accessibilityHidden(true)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Theme.mutedForeground)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Hides the reasoning" : "Shows the reasoning")
            // Room for Copy, so a large text size wraps the title instead of running under it.
            .padding(.trailing, expanded && !isThinking ? 44 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Once the thinking is done, as on the web.
            .overlay(alignment: .trailing) {
                if expanded, !isThinking { copyButton }
            }

            if expanded {
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.border)
                        .frame(width: 2)
                    // Parsed afresh while it streams and cached once done, as a reply's text is.
                    MarkdownView(text: text, isStreaming: isThinking)
                        .font(.subheadline)
                        .foregroundStyle(Theme.mutedForeground)
                }
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
            } else if isThinking, let preview = lastLine {
                Text(preview)
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground.opacity(0.8))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Changes with every token; the header already says it is thinking.
                    .accessibilityHidden(true)
            }
        }
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = text
            Haptics.tap()
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.footnote.weight(.medium))
                .frame(minWidth: 44, minHeight: 28)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.mutedForeground)
        .accessibilityLabel(copied ? "Copied" : "Copy thinking")
    }

    /// The latest line of thinking, shown while collapsed so progress is visible.
    private var lastLine: String? {
        let lines = text.split(whereSeparator: \.isNewline)
        guard let last = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return nil
        }
        return String(last.suffix(160))
    }
}

// MARK: - Typing indicator

private struct TypingIndicator: View {
    @State private var animating = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Theme.mutedForeground)
                    .frame(width: 7, height: 7)
                    .opacity(animating ? 1 : 0.25)
                    .animation(
                        .easeInOut(duration: 0.6).repeatForever().delay(Double(index) * 0.2),
                        value: animating
                    )
            }
        }
        .padding(.vertical, 8)
        .onAppear { animating = true }
        .accessibilityLabel("Generating")
    }
}
