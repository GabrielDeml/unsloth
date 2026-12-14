// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import QuickLook
import SwiftUI

/// The main screen: top bar, transcript, composer, with the thread list in a
/// slide-over drawer on compact widths and docked beside the conversation on
/// regular widths (iPad). Both layouts are one view tree, so rotating or
/// resizing keeps drafts, attachments, open sheets and a running reply.
struct ChatScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var sidebarOpen = false
    @State private var dragOffset: CGFloat = 0
    /// Whether the docked sidebar was hidden; the drawer ignores it.
    @SceneStorage("chat.sidebarHidden") private var sidebarHidden = false
    /// Bumped to move focus into the chat search field.
    @State private var searchRequest = 0
    @State private var showModels = false
    @State private var showSettings = false
    /// Settings opens once the model list has closed.
    @State private var settingsAfterModels = false
    @State private var showStudio = false
    /// The chat Full Studio opens on, when it is opened for one.
    @State private var studioThreadID: String?
    /// A view inside the screen (composer, sidebar, a message) is showing a
    /// sheet, dialog or picker.
    @State private var childPresenting = false
    @State private var draft = ""
    @State private var editing: ChatMessage?
    /// A message chosen in "Jump to a message", until the transcript scrolls to it.
    @State private var jumpTarget: String?
    /// "Find in chat" is open, and the message holding its current match.
    @State private var finding = false
    @State private var findMark: FindMark?
    @State private var findFocusRequest = 0
    @FocusState private var composerFocused: Bool

    private var chat: ChatStore { app.chat }

    private static let dockedSidebarWidth: CGFloat = 300

    /// The sidebar sits beside the conversation instead of over it.
    private var isDocked: Bool { sizeClass == .regular }

    private var sidebarVisible: Bool { isDocked ? !sidebarHidden : sidebarOpen }

    var body: some View {
        GeometryReader { geometry in
            let docked = isDocked
            let sidebarWidth = docked ? Self.dockedSidebarWidth : min(geometry.size.width * 0.84, 340)
            let progress = docked ? 0 : drawerProgress(width: sidebarWidth)
            // In landscape the sidebar starts inside the leading safe area, so
            // it has that much further to go before it is off the screen.
            let hiddenShift = sidebarWidth + geometry.safeAreaInsets.leading

            ZStack(alignment: .leading) {
                mainColumn
                    .padding(.leading, docked && !sidebarHidden ? sidebarWidth : 0)
                    .offset(x: reduceMotion ? 0 : progress * sidebarWidth * 0.25)
                    .disabled(!docked && sidebarOpen)
                    .accessibilityHidden(!docked && sidebarOpen)

                Color.black
                    .opacity(0.32 * progress)
                    .ignoresSafeArea()
                    .allowsHitTesting(!docked && sidebarOpen)
                    .onTapGesture { setSidebar(false) }
                    .accessibilityHidden(true)

                SidebarView(
                    isOpen: sidebarVisible,
                    focusSearch: searchRequest,
                    onSelect: closeDrawer,
                    onSettings: {
                        closeDrawer()
                        showSettings = true
                    },
                    onOpenStudio: {
                        closeDrawer()
                        studioThreadID = nil
                        showStudio = true
                    }
                )
                .frame(width: sidebarWidth)
                .overlay(alignment: .trailing) {
                    if docked {
                        Rectangle()
                            .fill(Theme.border)
                            .frame(width: 0.5)
                            .ignoresSafeArea()
                    }
                }
                .compositingGroup()
                .offset(x: docked ? (sidebarHidden ? -hiddenShift : 0) : (progress - 1) * hiddenShift)
                // VoiceOver's escape gesture closes the drawer.
                .accessibilityElement(children: .contain)
                .accessibilityAction(.escape) { closeDrawer() }
                .accessibilityHidden(!sidebarVisible)
                .shadow(color: .black.opacity(0.12 * progress), radius: 16, x: 4, y: 0)
            }
            .gesture(drawerGesture(width: sidebarWidth), including: docked ? .subviews : .all)
        }
        .onPreferenceChange(ChatPresentingKey.self) { childPresenting = $0 }
        .environment(\.openChatInStudio, OpenChatInStudioAction { threadID in
            studioThreadID = threadID
            showStudio = true
        })
        .background(Theme.background.ignoresSafeArea())
        .sheet(isPresented: $showModels, onDismiss: {
            if settingsAfterModels {
                settingsAfterModels = false
                showSettings = true
            }
        }) {
            ModelPickerSheet()
        }
        // The model list asks for itself while it is open.
        .modelSwapConfirmation(isEnabled: !showModels)
        .sheet(isPresented: $showSettings) {
            SettingsSheet()
        }
        // Outside the sheets above, so the model list can open Settings too.
        .environment(\.openChatSettings, OpenChatSettingsAction(handler: openSettings))
        .fullScreenCover(isPresented: $showStudio, onDismiss: {
            // Chats, models and connections may have changed in the web app.
            Task { await chat.refreshOnForeground() }
        }) {
            if let server = app.serverURL {
                StudioWebScreen(server: server, api: app.api, threadID: studioThreadID)
            }
        }
        .onChange(of: chat.currentThreadID) { _, threadID in
            editing = nil
            closeFind()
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
        .onChange(of: sizeClass) { _, _ in
            // The drawer is closed whenever the layout switches, so a later
            // switch back to compact does not find it half open.
            sidebarOpen = false
            dragOffset = 0
        }
        .onChange(of: app.modelListRequests) { _, _ in
            composerFocused = false
            showModels = true
        }
        .focusedSceneValue(\.chatShell, shellActions)
        .task { await chat.refreshSendShortcut() }
    }

    /// What the keyboard shortcuts in `ChatCommands` act on. Shortcuts are
    /// off while a sheet, dialog or picker covers the chat.
    private var shellActions: ChatShellActions {
        ChatShellActions(
            isAvailable: !(showModels || showSettings || showStudio || childPresenting
                || chat.swapConfirmation != nil),
            isGenerating: chat.isGenerating,
            sidebarVisible: sidebarVisible,
            isDocked: isDocked,
            reducesMotion: reduceMotion,
            newChat: {
                chat.newChat()
                closeDrawer()
                composerFocused = true
            },
            stop: { chat.stop() },
            searchChats: focusSearch,
            toggleSidebar: toggleSidebar,
            openSettings: {
                closeDrawer()
                showSettings = true
            },
            chooseModel: {
                composerFocused = false
                showModels = true
            }
        )
    }

    // MARK: Main column

    private var mainColumn: some View {
        VStack(spacing: 0) {
            topBar
            ComparePaneBar()
            ChatModelHintBar(onChooseModel: { showModels = true })
            if finding {
                FindInChatBar(focusRequest: findFocusRequest, onMark: { mark, scroll in
                    findMark = mark
                    if scroll, let mark { jumpTarget = mark.messageID }
                }, onClose: closeFind)
            }
            ZStack(alignment: .top) {
                TranscriptView(
                    draft: $draft,
                    jumpTarget: $jumpTarget,
                    findMark: findMark,
                    onChooseModel: { showModels = true },
                    onEdit: { message in
                        editing = message
                        draft = message.text
                        composerFocused = true
                    }
                )
                // A chat starts at its latest page, following new text.
                .id(chat.currentThreadID ?? "new")
                if let banner = chat.banner {
                    BannerView(
                        message: banner,
                        isNotice: banner == chat.noticeText,
                        action: bannerAction(for: banner)
                    ) { chat.banner = nil }
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                        .frame(maxWidth: 760)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .task(id: banner) {
                            // A notice with an action stays up long enough to use it.
                            let seconds = bannerAction(for: banner) == nil ? 7 : 20
                            try? await Task.sleep(for: .seconds(seconds))
                            if chat.banner == banner { chat.banner = nil }
                        }
                }
            }
            .animation(.snappy(duration: 0.25), value: chat.banner)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composerOrNotice
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 8)
                // Lines up with the transcript's reading width on wide screens.
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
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

    /// The Undo a notice offers: of a file rewind, or of a rewritten draft
    /// while the composer still shows that chat and edit.
    private func bannerAction(for banner: String) -> BannerAction? {
        if let undo = chat.rewindUndo(offeredBy: banner) {
            return BannerAction(title: "Undo", isDisabled: chat.replyingThreadIDs.contains(undo.threadID)) {
                Task { await chat.undoRewind() }
            }
        }
        if let undo = chat.draftRewriteUndo(offeredBy: banner), undo.editingID == editing?.id {
            return BannerAction(title: "Undo") {
                chat.draftRewriteUndo = nil
                chat.banner = nil
                draft = undo.before
            }
        }
        return nil
    }

    /// A character chat continues in the web app, which writes its replies
    /// in character, so it has no composer here; an archived chat is read
    /// until it is restored.
    @ViewBuilder
    private var composerOrNotice: some View {
        if chat.openChatIsArchived {
            ArchivedChatNotice { await chat.restoreOpenArchivedChat() }
        } else if chat.openChatIsCharacterChat {
            CharacterChatNotice(onStop: chat.isGenerating ? { chat.stop() } : nil) {
                studioThreadID = chat.currentThreadID
                showStudio = true
            }
        } else {
            VStack(spacing: 6) {
                if chat.openChatIsTemporary {
                    Label("Temporary chat · deleted when you leave it", systemImage: "timer")
                        .font(.footnote)
                        .foregroundStyle(Theme.mutedForeground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        // Over the transcript, which shows through above the composer.
                        .background(Theme.secondary, in: Capsule())
                }
                ComposerView(text: $draft, editing: $editing, focused: $composerFocused)
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            BarButton(systemImage: "sidebar.left", label: isDocked ? (sidebarHidden ? "Show sidebar" : "Hide sidebar") : "Chats") {
                toggleSidebar()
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
                    if chat.loadProgress == nil, let usage = chat.openChatContextUsage,
                       ContextUsageRing.shows(used: usage.used, window: usage.window) {
                        ContextUsageRing(used: usage.used, window: usage.window)
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.mutedForeground)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Theme.foreground)
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .frame(minHeight: 36)
                .background(Theme.secondary, in: Capsule())
                .contentShape(.hoverEffect, Capsule())
                .hoverEffect(.highlight)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Model: \(chat.activeModelTitle)")
            .accessibilityHint("Choose which model answers")

            Spacer(minLength: 4)

            ChatActionsMenu(onJump: { jumpTarget = $0 }, onFind: {
                composerFocused = false
                finding = true
                findFocusRequest += 1
            })

            BarButton(systemImage: "square.and.pencil", label: "New chat") {
                chat.newChat()
                Haptics.tap()
            }
            .contextMenu {
                Button {
                    Task { await chat.startTemporaryChat() }
                } label: {
                    Label("Temporary chat", systemImage: "timer")
                }
            }
            .opacity(chat.currentThreadID == nil && chat.messages.isEmpty ? 0.35 : 1)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 48)
        .clearingWindowControls()
    }

    /// Opens Settings, after closing the model list when it is open: one
    /// sheet cannot open while the other is still on screen.
    private func openSettings() {
        composerFocused = false
        if showModels {
            settingsAfterModels = true
            showModels = false
        } else {
            showSettings = true
        }
    }

    private func closeFind() {
        finding = false
        findMark = nil
    }

    // MARK: Drawer

    private func drawerProgress(width: CGFloat) -> CGFloat {
        let base: CGFloat = sidebarOpen ? 1 : 0
        return min(max(base + dragOffset / width, 0), 1)
    }

    private var sidebarAnimation: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.28)
    }

    private func setSidebar(_ open: Bool) {
        withAnimation(sidebarAnimation) {
            sidebarOpen = open
            dragOffset = 0
        }
    }

    /// Closes the drawer after a choice in it; the docked sidebar stays.
    private func closeDrawer() {
        if !isDocked, sidebarOpen { setSidebar(false) }
    }

    private func toggleSidebar() {
        if isDocked {
            withAnimation(sidebarAnimation) { sidebarHidden.toggle() }
        } else {
            if !sidebarOpen { composerFocused = false }
            setSidebar(!sidebarOpen)
        }
    }

    private func focusSearch() {
        if isDocked {
            if sidebarHidden { withAnimation(sidebarAnimation) { sidebarHidden = false } }
        } else if !sidebarOpen {
            composerFocused = false
            setSidebar(true)
        }
        searchRequest += 1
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
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Binding var draft: String
    @Binding var jumpTarget: String?
    var findMark: FindMark?
    var onChooseModel: () -> Void
    var onEdit: (ChatMessage) -> Void

    /// Whether the view keeps up with new text. Scrolling back turns it off;
    /// reaching the end again turns it on.
    @State private var isFollowing = true
    @State private var lastScroll = ScrollSnapshot()
    /// How many of the latest messages are laid out. Older ones are added on
    /// request, which keeps opening a very long chat quick.
    @State private var shownCount = TranscriptView.pageSize
    /// A file a link in a reply points at, open in Quick Look.
    @State private var linkedFile: URL?
    @State private var linkDownload: Task<Void, Never>?

    private static let pageSize = 40
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
                        let compactionNotices = chat.compactionNotices
                        let modelSwitches = chat.modelSwitches
                        let scheduledTaskPrompts = chat.scheduledTaskPrompts
                        let forkAnchorID = chat.forkAnchorID
                        // The web app's hidden character-chat turns are not drawn.
                        ForEach(chat.messages.suffix(shownCount).filter { !$0.isHiddenRoleplayTurn }) { message in
                            if let truncation = compactionNotices[message.id] {
                                CompactionDivider(truncation: truncation)
                            }
                            if let change = modelSwitches[message.id] {
                                // Sits with the question below it, not a full gap away.
                                ModelSwitchCaption(change: change)
                                    .padding(.bottom, -16)
                            }
                            if scheduledTaskPrompts.contains(message.id) {
                                ScheduledTaskCaption()
                                    .padding(.bottom, -16)
                            }
                            let research = chat.researchRun(for: message)
                            if let research, !research.isTerminal {
                                ResearchCard(run: research)
                                    .id(message.id)
                            } else {
                                if let research {
                                    ResearchOutcome(run: research)
                                }
                                MessageRow(
                                    message: message.hidingResearchHandoff,
                                    isLast: message.id == chat.messages.last?.id,
                                    canRegenerate: chat.canSend && chat.hasModel && message.researchRunID == nil,
                                    onRegenerate: { chat.regenerate() },
                                    onEdit: message.role == .user && chat.canSend ? { onEdit(message) } : nil
                                )
                                .equatable()
                                .background {
                                    if let findMark, findMark.messageID == message.id {
                                        FindMatchOutline().id(findMark.serial)
                                    }
                                }
                                .id(message.id)
                                if let research, research.canRetry {
                                    ResearchRetryButton(run: research)
                                }
                            }
                            if message.id == forkAnchorID {
                                ForkDivider()
                            }
                        }
                        if chat.openChatCompactionPending, let threadID = chat.currentThreadID {
                            PendingCompactionDivider(summarizes: chat.cloudModel != nil) {
                                chat.cancelCompaction(of: threadID)
                            }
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
                .startingAtBottom { proxy.scrollTo(bottomID, anchor: .bottom) }
                .scrollDismissesKeyboard(.interactively)
                .environment(\.openURL, OpenURLAction(handler: openLink))
                .quickLookPreview($linkedFile)
                .onChange(of: linkedFile) { old, new in
                    if new == nil, let old { SandboxFileDownloads.discard(old) }
                }
                .presentsOverChat(linkedFile != nil)
                .onDisappear { linkDownload?.cancel() }
                .overlay {
                    if linkDownload != nil {
                        ProgressView()
                            .padding(16)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .accessibilityLabel("Opening the file")
                    }
                }
                .overlay(alignment: .bottom) {
                    if !isFollowing {
                        Button {
                            isFollowing = true
                            withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(bottomID, anchor: .bottom) }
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
                        .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                        .accessibilityLabel("Scroll to latest")
                    }
                }
                .animation(.snappy(duration: 0.2), value: isFollowing)
                .onChange(of: chat.streamTick) { _, _ in
                    guard isFollowing else { return }
                    proxy.scrollTo(bottomID, anchor: .bottom)
                }
                .onChange(of: chat.isGenerating) { _, generating in
                    // A reply that ended gains its notes and actions row
                    // below the text; keep them in view too.
                    guard !generating, isFollowing else { return }
                    Task { @MainActor in
                        withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(bottomID, anchor: .bottom) }
                    }
                }
                .onChange(of: chat.openChatCompactionPending) { _, pending in
                    // "Compact now" adds its note below the last message: bring it into view.
                    guard pending else { return }
                    isFollowing = true
                    Task { @MainActor in
                        withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(bottomID, anchor: .bottom) }
                    }
                }
                .onChange(of: viewport.size.height) { old, new in
                    // The keyboard came up or the composer grew (an
                    // attachment, a longer draft): keep the end in view.
                    guard isFollowing, new < old else { return }
                    proxy.scrollTo(bottomID, anchor: .bottom)
                }
                .onChange(of: chat.messages.count) { old, new in
                    // A new turn always jumps to the tail, even if scrolled up.
                    // Showing another version of an earlier message does not.
                    guard new > old else { return }
                    if chat.keepsScrollPosition {
                        chat.keepsScrollPosition = false
                        return
                    }
                    isFollowing = true
                    withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(bottomID, anchor: .bottom) }
                }
                .onChange(of: jumpTarget) { _, id in
                    guard let id else { return }
                    jumpTarget = nil
                    jump(to: id, proxy)
                }
            }
            }
        }
    }

    /// A link to a file the chat's tools wrote is fetched with the session
    /// and opened here; every other link opens as usual.
    private func openLink(_ url: URL) -> OpenURLAction.Result {
        guard let threadID = chat.currentThreadID,
              let file = MarkdownImageSource.linkedFile(url.absoluteString, session: chat.sandboxSessionID(for: threadID))
        else { return .systemAction }
        guard linkDownload == nil else { return .handled }
        let chat = chat
        linkDownload = Task {
            defer { linkDownload = nil }
            linkedFile = await SandboxFileDownloads.open(file, for: chat)
        }
        return .handled
    }

    /// Lays out one more page of older messages, keeping the message that
    /// was at the top where it is.
    private func earlierMessagesButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            let anchor = chat.messages.suffix(shownCount).first { !$0.isHiddenRoleplayTurn }?.id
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

    /// Lays out older messages down to the chosen one if it is not shown
    /// yet, then brings it to the top.
    private func jump(to id: String, _ proxy: ScrollViewProxy) {
        guard let index = chat.messages.firstIndex(where: { $0.id == id }) else { return }
        let needed = chat.messages.count - index
        let pages = needed > shownCount
        isFollowing = false
        if pages { shownCount = needed }
        Task { @MainActor in
            withAnimation(pages || reduceMotion ? nil : .snappy) { proxy.scrollTo(id, anchor: .top) }
            // A message near the end cannot reach the top: the transcript
            // stays at the bottom and goes on following new text.
            try? await Task.sleep(for: .milliseconds(500))
            if lastScroll.metrics.hiddenBelow <= bottomSlack { isFollowing = true }
        }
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
                    .accessibilityHidden(true)
                Text("Couldn't load this chat.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mutedForeground)
                Button {
                    chat.retryLoadingMessages()
                } label: {
                    Text("Try again")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 6)
                        .frame(minHeight: 40)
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
                        .frame(width: isShort ? 56 : 88, height: isShort ? 56 : 88)
                        .padding(.bottom, isShort ? 8 : 14)
                        .accessibilityHidden(true)
                    WelcomeLine(name: app.greetingName, custom: app.greetingText)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Theme.foreground)
                    // Says where the chat will be kept, so the project's
                    // instructions and documents are expected.
                    if let project = chat.newChatProject {
                        Label("New chat in \(project.name)", systemImage: "folder")
                            .font(.subheadline)
                            .foregroundStyle(Theme.mutedForeground)
                            .multilineTextAlignment(.center)
                            .padding(.top, 6)
                    }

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
                                    .padding(.vertical, 6)
                                    .frame(minHeight: 40)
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
                .padding(.top, isShort ? 12 : 72)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    /// A phone on its side: the greeting is drawn smaller, so the
    /// suggestions stay on screen.
    private var isShort: Bool { verticalSizeClass == .compact }

    private static let suggestions: [(icon: String, title: String, prompt: String)] = [
        ("lightbulb", "Explain a concept", "Explain how attention works in a transformer, in plain language."),
        ("chevron.left.forwardslash.chevron.right", "Write some code", "Write a Python function that merges overlapping intervals, with tests."),
        ("text.alignleft", "Draft something", "Draft a short, friendly email asking to reschedule a meeting to next week."),
        ("sparkles", "Brainstorm ideas", "Brainstorm ten weekend project ideas that use a local language model."),
    ]

    private var suggestionGrid: some View {
        // One column at the largest text sizes, so titles are not squeezed.
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10) {
            ForEach(Self.suggestions, id: \.title) { suggestion in
                Button {
                    draft = suggestion.prompt
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: suggestion.icon)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.primary)
                            .frame(minHeight: 20)
                            .accessibilityHidden(true)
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

extension View {
    /// Opens a scroll view at its end. Only the starting position is set:
    /// anchoring size changes as well would move the text being read every
    /// time a streaming reply grows or a card is opened. iOS 17 can only
    /// anchor both, so there the view is scrolled to its end once instead.
    @ViewBuilder
    func startingAtBottom(_ scrollToEnd: @escaping () -> Void) -> some View {
        if #available(iOS 18.0, *) {
            defaultScrollAnchor(.bottom, for: .initialOffset)
        } else {
            onAppear(perform: scrollToEnd)
        }
    }

    /// Keeps a bar the app draws itself clear of the window controls
    /// iPadOS 26 puts in a window's top leading corner. They are not part
    /// of the safe area; only system bars move aside for them on their own.
    @ViewBuilder
    func clearingWindowControls() -> some View {
        if #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .pad {
            containerCornerOffset(.leading, sizeToFit: true)
        } else {
            self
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
                .contentShape(.hoverEffect, Circle())
                .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.iconForeground)
        .accessibilityLabel(label)
        // The glyph keeps its size; at large text sizes a long press shows it enlarged.
        .accessibilityShowsLargeContentViewer {
            Label(label, systemImage: systemImage)
        }
    }
}

private struct BannerAction {
    let title: String
    var isDisabled = false
    let run: () -> Void
}

private struct BannerView: View {
    let message: String
    /// News rather than a problem: no warning mark.
    var isNotice = false
    var action: BannerAction?
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isNotice ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(isNotice ? Theme.primary : Theme.destructive)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Theme.foreground)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(5)
            if let action {
                Button(action.title, action: action.run)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .buttonStyle(.plain)
                    .disabled(action.isDisabled)
                    .opacity(action.isDisabled ? 0.4 : 1)
            }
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
                .strokeBorder(isNotice ? Theme.border : Theme.destructive.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
    }
}
