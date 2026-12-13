// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The main screen: top bar, transcript, composer, with the thread list in a
/// slide-over drawer.
struct ChatScreen: View {
    @Environment(AppModel.self) private var app

    @State private var sidebarOpen = false
    @State private var dragOffset: CGFloat = 0
    @State private var showModels = false
    @State private var showSettings = false
    @State private var showStudio = false
    @State private var draft = ""
    @State private var editing: ChatMessage?
    @FocusState private var composerFocused: Bool

    private var chat: ChatStore { app.chat }

    var body: some View {
        GeometryReader { geometry in
            let drawerWidth = min(geometry.size.width * 0.84, 340)
            let progress = drawerProgress(width: drawerWidth)

            ZStack(alignment: .leading) {
                mainColumn
                    .offset(x: progress * drawerWidth * 0.25)
                    .disabled(sidebarOpen)
                    .accessibilityHidden(sidebarOpen)

                Color.black
                    .opacity(0.32 * progress)
                    .ignoresSafeArea()
                    .allowsHitTesting(sidebarOpen)
                    .onTapGesture { setSidebar(false) }

                SidebarView(
                    isOpen: sidebarOpen,
                    onSelect: { setSidebar(false) },
                    onSettings: {
                        setSidebar(false)
                        showSettings = true
                    },
                    onOpenStudio: {
                        setSidebar(false)
                        showStudio = true
                    }
                )
                .frame(width: drawerWidth)
                .compositingGroup()
                .offset(x: (progress - 1) * drawerWidth)
                .accessibilityHidden(!sidebarOpen)
                .shadow(color: .black.opacity(0.12 * progress), radius: 16, x: 4, y: 0)
            }
            .gesture(drawerGesture(width: drawerWidth))
        }
        .background(Theme.background.ignoresSafeArea())
        .sheet(isPresented: $showModels) {
            ModelPickerSheet()
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet()
        }
        .fullScreenCover(isPresented: $showStudio, onDismiss: {
            // Chats, models and connections may have changed in the web app.
            Task { await chat.refreshOnForeground() }
        }) {
            if let server = app.serverURL {
                StudioWebScreen(server: server, api: app.api)
            }
        }
        .onChange(of: chat.currentThreadID) { _, threadID in
            editing = nil
            // Each chat keeps its own unsent text.
            draft = chat.drafts.text(for: threadID)
        }
        .onChange(of: draft) { _, text in
            // Text being edited belongs to a sent message, not the draft.
            guard editing == nil else { return }
            chat.drafts.set(text, for: chat.currentThreadID)
        }
        .task {
            if editing == nil { draft = chat.drafts.text(for: chat.currentThreadID) }
        }
    }

    // MARK: Main column

    private var mainColumn: some View {
        VStack(spacing: 0) {
            topBar
            ZStack(alignment: .top) {
                TranscriptView(
                    draft: $draft,
                    onChooseModel: { showModels = true },
                    onEdit: { message in
                        editing = message
                        draft = message.text
                        composerFocused = true
                    }
                )
                if let banner = chat.banner {
                    BannerView(message: banner) { chat.banner = nil }
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task(id: banner) {
                            try? await Task.sleep(for: .seconds(7))
                            if chat.banner == banner { chat.banner = nil }
                        }
                }
            }
            .animation(.snappy(duration: 0.25), value: chat.banner)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComposerView(text: $draft, editing: $editing, focused: $composerFocused)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 8)
                .background(
                    LinearGradient(
                        colors: [Theme.background.opacity(0), Theme.background],
                        startPoint: .top,
                        endPoint: UnitPoint(x: 0.5, y: 0.35)
                    )
                    .ignoresSafeArea(edges: .bottom)
                )
        }
        .background(Theme.background)
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            BarButton(systemImage: "sidebar.left", label: "Chats") {
                composerFocused = false
                setSidebar(true)
            }

            Spacer(minLength: 4)

            Button {
                composerFocused = false
                showModels = true
            } label: {
                HStack(spacing: 6) {
                    if chat.loadProgress != nil {
                        ProgressView().controlSize(.small)
                    }
                    Text(InferenceStatus.trimSuffix(chat.loadProgress?.displayName ?? chat.activeModelTitle))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.mutedForeground)
                }
                .foregroundStyle(Theme.foreground)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Theme.secondary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Model: \(chat.activeModelTitle)")

            Spacer(minLength: 4)

            ChatActionsMenu()

            BarButton(systemImage: "square.and.pencil", label: "New chat") {
                chat.newChat()
                Haptics.tap()
            }
            .disabled(chat.isGenerating)
            .opacity(chat.currentThreadID == nil && chat.messages.isEmpty ? 0.35 : 1)
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
    }

    // MARK: Drawer

    private func drawerProgress(width: CGFloat) -> CGFloat {
        let base: CGFloat = sidebarOpen ? 1 : 0
        return min(max(base + dragOffset / width, 0), 1)
    }

    private func setSidebar(_ open: Bool) {
        withAnimation(.snappy(duration: 0.28)) {
            sidebarOpen = open
            dragOffset = 0
        }
    }

    private func drawerGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                let horizontal = abs(value.translation.width) > abs(value.translation.height) * 1.4
                guard horizontal else { return }
                if sidebarOpen {
                    dragOffset = min(0, value.translation.width)
                } else if value.startLocation.x < 44 {
                    dragOffset = max(0, value.translation.width)
                }
            }
            .onEnded { value in
                guard dragOffset != 0 else { return }
                let projected = value.predictedEndTranslation.width
                let open = sidebarOpen ? projected > -width * 0.4 : projected > width * 0.4
                if open != sidebarOpen { composerFocused = false }
                setSidebar(open)
            }
    }
}

// MARK: - Transcript

private struct TranscriptView: View {
    @Environment(AppModel.self) private var app
    @Binding var draft: String
    var onChooseModel: () -> Void
    var onEdit: (ChatMessage) -> Void

    /// Whether the view keeps up with new text. Scrolling back turns it off;
    /// reaching the end again turns it on.
    @State private var isFollowing = true
    @State private var lastScroll = ScrollSnapshot()
    /// How many of the latest messages are laid out. Older ones are added on
    /// request, which keeps opening a very long chat quick.
    @State private var shownCount = TranscriptView.pageSize

    private static let pageSize = 40

    private var chat: ChatStore { app.chat }
    private let bottomID = "transcript-bottom"
    private let scrollSpace = "transcript-scroll"
    /// How far from the end still counts as following the conversation.
    private let bottomSlack: CGFloat = 48

    var body: some View {
        if chat.messages.isEmpty {
            emptyState
        } else {
            GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    // Not lazy on purpose: a lazy stack guesses the height of
                    // rows it has not laid out, and with replies that can be
                    // many screens tall those guesses leave the view on blank
                    // space. Exact heights keep scrolling to the end reliable.
                    VStack(alignment: .leading, spacing: 24) {
                        if chat.messages.count > shownCount {
                            earlierMessagesButton(proxy)
                        }
                        ForEach(chat.messages.suffix(shownCount)) { message in
                            MessageRow(
                                message: message,
                                isLast: message.id == chat.messages.last?.id,
                                canRegenerate: chat.canSend && chat.hasModel,
                                onRegenerate: { chat.regenerate() },
                                onEdit: message.role == .user && chat.canSend ? { onEdit(message) } : nil
                            )
                            .equatable()
                            .id(message.id)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id(bottomID)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
                    .frame(maxWidth: 760)
                    // Short chats start at the top instead of hugging the composer.
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                    .reportingFrame(in: scrollSpace)
                }
                .coordinateSpace(name: scrollSpace)
                .onScrollMetricsChange(viewportHeight: viewport.size.height, updateFollowing)
                .startingAtBottom()
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .bottom) {
                    if !isFollowing {
                        Button {
                            isFollowing = true
                            withAnimation(.snappy) { proxy.scrollTo(bottomID, anchor: .bottom) }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 36, height: 36)
                                .foregroundStyle(Theme.foreground)
                                .background(Theme.card, in: Circle())
                                .overlay(Circle().strokeBorder(Theme.border, lineWidth: 0.5))
                                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 16)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityLabel("Scroll to latest")
                    }
                }
                .animation(.snappy(duration: 0.2), value: isFollowing)
                .onChange(of: chat.streamTick) { _, _ in
                    guard isFollowing else { return }
                    proxy.scrollTo(bottomID, anchor: .bottom)
                }
                .onChange(of: chat.messages.count) { old, new in
                    // A new turn always jumps to the tail, even if scrolled up.
                    guard new > old else { return }
                    isFollowing = true
                    withAnimation(.snappy) { proxy.scrollTo(bottomID, anchor: .bottom) }
                }
            }
            }
            .id(chat.currentThreadID ?? "new")
        }
    }

    /// Lays out one more page of older messages, keeping the message that
    /// was at the top where it is.
    private func earlierMessagesButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            let anchor = chat.messages.suffix(shownCount).first?.id
            isFollowing = false
            shownCount += Self.pageSize
            guard let anchor else { return }
            Task { @MainActor in proxy.scrollTo(anchor, anchor: .top) }
        } label: {
            Text("Show earlier messages")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.mutedForeground)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Theme.secondary, in: Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    /// Decides from one scroll update whether to keep following new text.
    /// Only the reader moving back toward older messages stops it: text that
    /// grows faster than the view can scroll must not, or a long reply would
    /// stop being followed on its own.
    private func updateFollowing(_ scroll: ScrollMetrics) {
        let previous = lastScroll.metrics
        lastScroll.metrics = scroll
        let movedBack = scroll.top < previous.top - 1
        // Content that got shorter (a reply being replaced) also moves the
        // position back, without the reader having done anything.
        let shrank = scroll.contentHeight < previous.contentHeight - 1
        var following = isFollowing
        if movedBack, !shrank, scroll.hiddenBelow > 8 {
            following = false
        } else if scroll.hiddenBelow <= bottomSlack, !movedBack || shrank {
            following = true
        }
        if following != isFollowing { isFollowing = following }
    }

    @ViewBuilder
    private var emptyState: some View {
        if chat.isLoadingMessages {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if chat.messagesLoadFailed {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.bubble")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.mutedForeground)
                Text("Couldn't load this chat.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mutedForeground)
                Button {
                    chat.retryLoadingMessages()
                } label: {
                    Text("Try again")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .frame(height: 40)
                        .foregroundStyle(Theme.primaryForeground)
                        .background(Theme.primary, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    Image("Mascot")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 88, height: 88)
                        .padding(.bottom, 14)
                    Text("How can I help?")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Theme.foreground)

                    if chat.hasModel {
                        suggestionGrid
                            .padding(.top, 26)
                    } else if chat.loadProgress == nil {
                        VStack(spacing: 14) {
                            Text("No model is selected yet.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.mutedForeground)
                            Button(action: onChooseModel) {
                                Text("Choose a model")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 18)
                                    .frame(height: 40)
                                    .foregroundStyle(Theme.primaryForeground)
                                    .background(Theme.primary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 12)
                    } else {
                        Text("Loading \(chat.loadProgress?.displayName ?? "model")…")
                            .font(.subheadline)
                            .foregroundStyle(Theme.mutedForeground)
                            .padding(.top, 12)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 72)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private static let suggestions: [(icon: String, title: String, prompt: String)] = [
        ("lightbulb", "Explain a concept", "Explain how attention works in a transformer, in plain language."),
        ("chevron.left.forwardslash.chevron.right", "Write some code", "Write a Python function that merges overlapping intervals, with tests."),
        ("text.alignleft", "Draft something", "Draft a short, friendly email asking to reschedule a meeting to next week."),
        ("sparkles", "Brainstorm ideas", "Brainstorm ten weekend project ideas that use a local language model."),
    ]

    private var suggestionGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            ForEach(Self.suggestions, id: \.title) { suggestion in
                Button {
                    draft = suggestion.prompt
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: suggestion.icon)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.primary)
                            .frame(height: 20)
                        Text(suggestion.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.foreground)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private extension View {
    /// Opens a scroll view at its end. Where the system allows it, only the
    /// starting position is anchored: anchoring size changes as well would
    /// pull the reader back to the end every time a streaming reply grows.
    @ViewBuilder
    func startingAtBottom() -> some View {
        if #available(iOS 18.0, *) {
            defaultScrollAnchor(.bottom, for: .initialOffset)
        } else {
            defaultScrollAnchor(.bottom)
        }
    }
}

/// Where a scroll view is: how far it is from the top, how much content is
/// out of sight below, and how tall the content is.
private struct ScrollMetrics: Equatable {
    var top: CGFloat = 0
    var hiddenBelow: CGFloat = 0
    var contentHeight: CGFloat = 0
}

/// The last scroll position seen. A reference, so that recording it on every
/// scroll frame does not invalidate the view.
private final class ScrollSnapshot {
    var metrics = ScrollMetrics()
}

/// The frame of scrolled content in its scroll view's space. Only used where
/// the system cannot report scroll geometry itself.
private struct ContentFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        // Views that do not report keep the measurement that was made.
        value = nextValue() ?? value
    }
}

private extension View {
    /// On scrolled content: publishes its frame for `onScrollMetricsChange`.
    @ViewBuilder
    func reportingFrame(in space: String) -> some View {
        if #available(iOS 18.0, *) {
            self
        } else {
            background {
                GeometryReader { content in
                    Color.clear.preference(key: ContentFrameKey.self, value: content.frame(in: .named(space)))
                }
            }
        }
    }

    /// On a scroll view: calls `action` whenever it scrolls or its content
    /// changes size.
    @ViewBuilder
    func onScrollMetricsChange(viewportHeight: CGFloat, _ action: @escaping (ScrollMetrics) -> Void) -> some View {
        if #available(iOS 18.0, *) {
            onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(
                    top: geometry.visibleRect.minY,
                    hiddenBelow: geometry.contentSize.height - geometry.visibleRect.maxY,
                    contentHeight: geometry.contentSize.height
                )
            } action: { _, metrics in
                action(metrics)
            }
        } else {
            onPreferenceChange(ContentFrameKey.self) { frame in
                guard let frame else { return }
                action(ScrollMetrics(
                    top: -frame.minY,
                    hiddenBelow: frame.maxY - viewportHeight,
                    contentHeight: frame.height
                ))
            }
        }
    }
}

// MARK: - Small pieces

struct BarButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.iconForeground)
        .accessibilityLabel(label)
    }
}

private struct BannerView: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.destructive)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Theme.foreground)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(5)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.mutedForeground)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.destructive.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
    }
}
