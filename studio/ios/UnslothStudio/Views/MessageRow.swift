// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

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
            UserMessageView(message: message, onEdit: onEdit)
        case .assistant, .system:
            AssistantMessageView(
                message: message,
                isLast: isLast,
                showRegenerate: isLast && canRegenerate,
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

    /// How many messages a delete would remove, while it waits for confirmation.
    @State private var pendingDeleteCount: Int?

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let images = message.imageSources
            if !images.isEmpty {
                // Rows of three, so any number of images fits a phone's width.
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(Array(stride(from: 0, to: images.count, by: 3)), id: \.self) { start in
                        HStack(spacing: 6) {
                            ForEach(start..<min(start + 3, images.count), id: \.self) { index in
                                MessageImage(source: images[index])
                                    .frame(width: images.count == 1 ? 200 : 96, height: images.count == 1 ? 200 : 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .accessibilityLabel("Your image")
                            }
                        }
                    }
                }
            }
            let documents = message.attachments.filter { !$0.isImage }
            if !documents.isEmpty {
                SentDocumentsView(attachments: documents)
            }
            if !message.text.isEmpty {
                Text(message.text)
                    .font(.body)
                    .foregroundStyle(Theme.foreground)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityLabel("You: \(message.text)")
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = message.text
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        if let onEdit {
                            Button(action: onEdit) {
                                Label("Edit", systemImage: "pencil")
                            }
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
            }
            VersionPicker(messageID: message.id)
                .padding(.trailing, -6)
                .padding(.top, -4)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 56)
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
    }

    private var deleteTitle: String {
        let replies = (pendingDeleteCount ?? 2) - 1
        return replies == 1 ? "Delete this message and its reply?" : "Delete this message and its \(replies) replies?"
    }
}

/// Decodes `data:` URLs locally and loads remote images lazily.
struct MessageImage: View {
    let source: String

    var body: some View {
        if let image = Self.decode(source) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else if let url = URL(string: source), url.scheme?.hasPrefix("http") == true {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Theme.secondary
                }
            }
        } else {
            Theme.secondary.overlay(Image(systemName: "photo").foregroundStyle(Theme.mutedForeground))
        }
    }

    private static let cache = NSCache<NSString, UIImage>()

    private static func decode(_ source: String) -> UIImage? {
        guard source.hasPrefix("data:"), let comma = source.firstIndex(of: ",") else { return nil }
        let key = "\(source.count)-\(source.suffix(48))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = Data(base64Encoded: String(source[source.index(after: comma)...])),
              let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

// MARK: - Assistant

private struct AssistantMessageView: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    let isLast: Bool
    let showRegenerate: Bool
    let onRegenerate: () -> Void

    @State private var copied = false
    @State private var showsDetails = false

    private var hasAnswer: Bool {
        !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !message.reasoning.isEmpty {
                ReasoningView(
                    text: message.reasoning,
                    isThinking: message.isStreaming && !hasAnswer,
                    seconds: message.stats?.reasoningSeconds
                )
            }

            ForEach(Array(message.parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let text):
                    MarkdownView(text: text, isStreaming: message.isStreaming)
                        .foregroundStyle(Theme.foreground)
                case .toolCall(let call):
                    ToolCallView(call: call)
                case .image(let source):
                    MessageImage(source: source)
                        .frame(maxWidth: 280, maxHeight: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                case .file(let name):
                    Label(name, systemImage: "doc")
                        .font(.subheadline)
                        .foregroundStyle(Theme.mutedForeground)
                case .reasoning:
                    EmptyView()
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
            }

            if let error = message.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.destructive)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.destructive.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            } else if !message.isStreaming, let note = Self.endNote(message.incompleteReason) {
                Label(note, systemImage: "exclamationmark.circle")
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
        // Names the speaker when VoiceOver moves into the reply; its text,
        // cards and buttons stay separate elements inside.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reply")
        .sheet(isPresented: $showsDetails) {
            ResponseDetailsSheet(message: message)
        }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            VersionPicker(messageID: message.id)
            if hasAnswer {
                ActionButton(systemImage: copied ? "checkmark" : "doc.on.doc", label: "Copy") {
                    UIPasteboard.general.string = message.text
                    Haptics.tap()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        copied = false
                    }
                }
                ShareLink(item: message.text) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(Theme.iconForeground)
                .accessibilityLabel("Share")
            }
            if showRegenerate {
                ActionButton(systemImage: "arrow.clockwise", label: "Regenerate", action: onRegenerate)
            }
            moreMenu
            if let badge = statsBadge {
                Button {
                    showsDetails = true
                } label: {
                    Text(badge)
                        .font(.caption.monospaced())
                        .padding(.leading, 6)
                        .frame(minHeight: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.iconForeground)
                .accessibilityLabel("Response details")
                .accessibilityValue(badge)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, -8)
        .padding(.top, -4)
    }

    private var moreMenu: some View {
        Menu {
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
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .foregroundStyle(Theme.iconForeground)
        .accessibilityLabel("More")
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
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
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

            if expanded {
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.border)
                        .frame(width: 2)
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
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

    /// The latest line of thinking, shown while collapsed so progress is visible.
    private var lastLine: String? {
        let lines = text.split(whereSeparator: \.isNewline)
        guard let last = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return nil
        }
        return String(last.suffix(160))
    }
}

// MARK: - Tool calls (from chats created in the web UI)

private struct ToolCallView: View {
    @Environment(AppModel.self) private var app
    let call: ToolCall
    @State private var expanded = false

    /// The server is holding this call until the user allows or denies it.
    private var needsApproval: Bool {
        guard let approvalID = call.approvalID, call.result == nil else { return false }
        return !app.chat.decidedApprovals.contains(approvalID)
    }

    /// What the user is being asked to allow.
    private var approvalPrompt: String {
        if let url = Self.argument("url", in: call.arguments) {
            return "Open \(URL(string: url)?.host() ?? url)?"
        }
        return "Run \(call.name.replacingOccurrences(of: "_", with: " "))?"
    }

    private var icon: String {
        switch call.name {
        case "web_search": return "globe"
        case "web_fetch": return "link"
        case "python", "terminal", "code_execution": return "chevron.left.forwardslash.chevron.right"
        default: return "wrench.and.screwdriver"
        }
    }

    private var title: String {
        if call.name == "web_search", let query = Self.argument("query", in: call.arguments) {
            return (call.result == nil ? "Searching: " : "Searched: ") + query
        }
        if call.name == "web_search", let url = Self.argument("url", in: call.arguments) {
            return (call.result == nil ? "Reading: " : "Read: ") + (URL(string: url)?.host() ?? url)
        }
        return call.name.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private static func argument(_ key: String, in arguments: String) -> String? {
        guard let data = arguments.data(using: .utf8),
              let json = try? JSONValue(data: data) else { return nil }
        return json[key].string
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.caption.weight(.medium))
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if call.result == nil, !needsApproval {
                        ProgressView().controlSize(.mini)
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
            .accessibilityValue(call.result == nil && !needsApproval ? "In progress" : "")
            .accessibilityHint(expanded ? "Hides the details" : "Shows the details")

            if needsApproval {
                approvalCard
            }

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if !call.arguments.isEmpty {
                        Text(String(call.arguments.prefix(2000)))
                    }
                    if let result = call.result, !result.isEmpty {
                        Divider()
                        Text(String(result.prefix(4000)))
                    }
                }
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(Theme.mutedForeground)
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private var approvalCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(approvalPrompt)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.foreground)
            if let url = Self.argument("url", in: call.arguments) {
                Text(url)
                    .font(.caption)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button {
                    app.chat.decide(call, allow: true)
                    Haptics.tap()
                } label: {
                    Text("Allow")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .frame(minHeight: 34)
                        .foregroundStyle(Theme.primaryForeground)
                        .background(Theme.primary, in: Capsule())
                }
                .keyboardShortcut(.defaultAction)
                Button {
                    app.chat.decide(call, allow: false)
                    Haptics.tap()
                } label: {
                    Text("Deny")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .frame(minHeight: 34)
                        .foregroundStyle(Theme.foreground)
                        .background(Theme.secondary, in: Capsule())
                }
                .keyboardShortcut(.cancelAction)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 0.5)
        )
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
