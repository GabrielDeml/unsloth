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
        .onChange(of: chat.currentThreadID) { _, _ in
            editing = nil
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

    @State private var isAtBottom = true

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
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(chat.messages) { message in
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
                    .background {
                        // Where the content ends, measured from the top of
                        // the scroll view: equal to its height at the bottom.
                        GeometryReader { content in
                            Color.clear.preference(
                                key: ContentBottomKey.self,
                                value: content.frame(in: .named(scrollSpace)).maxY
                            )
                        }
                    }
                }
                .coordinateSpace(name: scrollSpace)
                .onPreferenceChange(ContentBottomKey.self) { contentBottom in
                    // Derived from the scroll position alone, so the state
                    // cannot feed back into the layout that produced it.
                    guard let contentBottom else { return }
                    let atBottom = contentBottom <= viewport.size.height + bottomSlack
                    if atBottom != isAtBottom { isAtBottom = atBottom }
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .bottom) {
                    if !isAtBottom {
                        Button {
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
                .animation(.snappy(duration: 0.2), value: isAtBottom)
                .task {
                    // A lazy stack guesses its height until the last rows are
                    // laid out, so the default anchor can land past the end
                    // of a chat with one very tall reply. Go to the real end,
                    // and once more when that layout has settled.
                    proxy.scrollTo(bottomID, anchor: .bottom)
                    try? await Task.sleep(for: .milliseconds(80))
                    proxy.scrollTo(bottomID, anchor: .bottom)
                }
                .onChange(of: chat.streamTick) { _, _ in
                    guard isAtBottom else { return }
                    proxy.scrollTo(bottomID, anchor: .bottom)
                }
                .onChange(of: chat.messages.count) { old, new in
                    // A new turn always jumps to the tail, even if scrolled up.
                    guard new > old else { return }
                    withAnimation(.snappy) { proxy.scrollTo(bottomID, anchor: .bottom) }
                }
            }
            }
            .id(chat.currentThreadID ?? "new")
        }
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

/// The bottom edge of the transcript's content in the scroll view's space.
private struct ContentBottomKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        // Views that do not report keep the measurement that was made.
        value = nextValue() ?? value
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
