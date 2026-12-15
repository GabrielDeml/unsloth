// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation
import UIKit

/// Thinking controls the active model offers.
struct ReasoningControls: Equatable {
    /// Whether a Think switch is offered; some models always think.
    var showsToggle: Bool
    var alwaysOn: Bool
    var levels: [String]
    var defaultLevel: String?
}

/// Chat state: the thread list, the open conversation, the server's model
/// runtime, and the streaming generation loop.
@MainActor
@Observable
final class ChatStore {
    // MARK: Observable state

    var threads: [ChatThread] = []
    private(set) var isLoadingThreads = false

    /// `nil` means a fresh chat that has not been saved yet.
    private(set) var currentThreadID: String? {
        didSet { if currentThreadID != oldValue { rewindUndo = nil; imageEdit = nil; cancelPictureLookups(); rememberOpenChat() } }
    }
    /// The generated picture the next message changes (ChatStore+ImageEdit).
    var imageEdit: ImageEditReference?
    var messages: [ChatMessage] = []
    private(set) var isLoadingMessages = false
    /// The open chat's history could not be fetched. Sending is held until a
    /// retry works, so a new message cannot be saved over the missing history.
    private(set) var messagesLoadFailed = false

    private(set) var status: InferenceStatus?
    private(set) var models: [LocalModel] = []
    private(set) var loadProgress: ModelLoadProgress?

    /// Connections saved on the server (cloud providers, other servers).
    private(set) var connections: [ProviderConnection] = []
    /// Every connection the server lists, switched on or not; nil until read.
    private(set) var savedConnections: [ProviderConnection]?
    /// A cloud model chosen in place of the model loaded on the server, or
    /// the model on this device (see OnDeviceModels).
    private(set) var cloudModel: CloudModel?
    /// The model that answers when the server keeps several loaded (see
    /// ChatStore+LoadedModels); `nil` is the server's active model.
    var loadedChoice: LoadedModel?

    /// Bumped on every streamed flush so the transcript can follow the tail.
    var streamTick = 0
    /// Tool calls the user has already allowed or denied.
    var decidedApprovals = Set<String>()

    /// Replies this device is writing or following, by assistant message id.
    var replies: [String: ReplyFollower] = [:]
    /// Chats the server reports as writing a reply, from any device.
    var serverReplyingThreadIDs = Set<String>()

    /// Every version of the open chat's messages, stored or sent from here,
    /// by id. `messages` is one path through them.
    @ObservationIgnored var records: [String: ChatMessage] = [:]
    /// Shown messages that have other versions, by id.
    var versionPositions: [String: VersionPosition] = [:]
    /// The version last shown below each message (root: ""), which switching
    /// back to a message returns to, as in the web app.
    @ObservationIgnored var shownChild: [String: String] = [:]
    /// Set when switching versions adds turns below, so the transcript keeps
    /// its place instead of jumping to the end.
    @ObservationIgnored var keepsScrollPosition = false
    /// Replies of the open chat shown with an error that never reached the
    /// server, so they are not taken as the parent of the next turn.
    @ObservationIgnored var unsavedReplyIDs = Set<String>()
    /// Messages sent or written here whose save did not reach the server, by
    /// id. Each is kept on screen and saved again (see saveUnsavedMessages).
    @ObservationIgnored var unsavedMessages: [String: ChatMessage] = [:]
    /// Live-stream replies the server holds only as a copy saved while they
    /// streamed, so their final copy in `unsavedMessages` still wins.
    @ObservationIgnored var partlySavedReplyIDs = Set<String>()
    /// Raised when the app leaves the foreground: live streams save their
    /// reply right away instead of at their next interval.
    @ObservationIgnored var liveSaveRequests = 0
    let branchHeads = BranchHeads()

    /// A user-facing error for the banner; cleared by the view.
    var banner: String?
    /// The banner with this text is news ("Sleeping until 5 PM"), not a
    /// problem, and is drawn without the warning mark.
    @ObservationIgnored var noticeText: String?

    /// Which Return chord sends from a hardware keyboard (the account's web preference).
    var sendShortcut = SendShortcut.enter
    /// The account's web setting that names the answering model on each reply.
    var showsResponseModel = false

    let settings = ChatSettings()
    let tools = ChatTools()
    let research = ChatResearch()
    /// Chats marked to compact with their next message.
    let compaction = CompactionRequests()
    /// The chat defaults saved with the account, used where neither the
    /// chat nor this device sets a value.
    var accountChatDefaults = AccountChatDefaults()
    /// The account's settings Settings can change (see ChatStore+AccountSettings).
    var accountSettings = AccountSettings()
    @ObservationIgnored let settingsWrites = ChatSettingsWrites()
    /// Counts reads of which projects have documents: the holder above is not
    /// observed, and the Tools menu has to follow them.
    var projectSourcesReads = 0
    /// The open chat was last used with a model on the server that is not loaded.
    var modelHint: ChatModelHint?
    /// The account's favorite models (see ChatStore+Favorites); nil until
    /// read, or on a server that does not keep them.
    var modelFavorites: ModelFavorites?
    /// The last favorites change sent, which the next one waits for.
    @ObservationIgnored var favoritesWrite: Task<Result<ModelFavorites, Error>, Never>?
    /// A model change the server refused while replies were running.
    var swapConfirmation: ModelSwapConfirmation?

    // MARK: Private

    let api: APIClient
    /// Reports errors the app shell must act on (expired session, Access login).
    var onFatalError: ((APIError) -> Void)?
    let notifications = ReplyNotifications()

    private var messageLoadTask: Task<Void, Never>?
    private var loadPollTask: Task<Void, Never>?
    /// The `/api/inference/load` request in flight, ended by Cancel.
    private var loadRequest: Task<JSONValue, Error>?
    var pendingTitleThreads = Set<String>()
    var deletedThreadIDs = Set<String>()
    /// Chats started here that the server has not confirmed creating yet.
    var unsyncedThreadIDs = Set<String>()
    /// Temporary chats this device made (see ChatStore+TemporaryChat), the
    /// one the server is still creating, and the server and account they belong to.
    var temporaryThreadIDs = Set<String>()
    var startingTemporaryChat: String?
    @ObservationIgnored var temporaryScope: String?
    private(set) var providerTraits: [String: ProviderTraits] = [:]
    @ObservationIgnored var backgroundTask = UIBackgroundTaskIdentifier.invalid
    /// Finished replies whose final save is still on its way to the server.
    var settlingReplies: [String: ReplyFollower] = [:]
    /// Counts the replies that started or ended here, by chat, so reading a
    /// chat in the background can tell this device's writes from others'.
    @ObservationIgnored var replyChanges: [String: Int] = [:]
    /// Runs this session followed to the end or gave up on, so a reload does
    /// not pick them up again.
    @ObservationIgnored var finishedRunIDs = Set<String>()
    /// Replaced on sign-out and server change, so late results of the old
    /// session are dropped.
    @ObservationIgnored var session = UUID()
    /// A chat to open once the list has loaded, from a tapped notification.
    @ObservationIgnored var pendingOpenThreadID: String?

    // Thread list: pins kept on the server, the account's auto-title choice,
    // composer drafts kept on this device, and the message search index.
    var pins = PinState()
    /// The web app's custom sections, and the chats made with characters.
    var sidebarSections = SidebarSections()
    var characterChatIDs = Set<String>()
    /// The account's projects (see ChatStore+Projects), and the one the new
    /// chat on screen starts in.
    var projects: [ChatProject] = []
    var newChatProjectID: String?
    /// The section the new chat on screen is filed in once it is sent.
    var newChatSectionID: String?
    /// Sent chats waiting to reach the server before they are filed in the
    /// section they were started from, by chat id.
    var sectionsAwaitingChats: [String: String] = [:]
    /// An archived chat open to read (see ChatStore+ArchivedChats).
    var archivedOpenThread: ChatThread?
    /// The server answers for projects, so they can be made here too.
    var hasProjects = false
    /// Chats with a finished reply not read yet (see ChatStore+Unread).
    var unreadThreadIDs = UnreadMarks.restore()
    @ObservationIgnored var replyWatch = ReplyWatch()
    /// Whether this server can put chats to sleep, and a tick bumped when a
    /// sleep time passes so the list draws again (see ChatStore+Sleep).
    var canSleepChats = false
    var sleepTick = 0
    @ObservationIgnored var sleepWatch = SleepWatch()
    /// The account's web setting for whether deleting a chat also deletes its files.
    var deletesChatFilesByDefault = false
    /// Bumped when Settings › Memory turns memory on or off for the account,
    /// so the open chat's Memory switch is read again.
    var accountMemoryChanges = 0
    /// The account's memory switch as last read; `nil` before a read, and on
    /// a server without memory, which then skips the foreground check.
    @ObservationIgnored var accountMemoryOn: Bool?
    /// Character chats whose characters were all deleted, which go on as ordinary chats.
    var castlessChatIDs = Set<String>()
    var autoTitle = false
    let drafts = ChatDrafts()
    let followUps = FollowUpQueue()
    /// Request fields this server's chat runs do not know yet (an older
    /// server), left out of later runs so they are not refused first.
    @ObservationIgnored var runFieldsRefused: Set<String> = []
    /// The server has no Rewind (an older server), so the item is hidden.
    var rewindUnsupported = false
    /// The open chat's last file rewind, which its notice offers to undo.
    var rewindUndo: RewindUndo?
    /// The composer's last rewritten draft, which its notice offers to undo.
    var draftRewriteUndo: DraftRewriteUndo?
    let search: ChatSearch

    init(api: APIClient) {
        self.api = api
        search = ChatSearch(api: api)
        notifications.onOpenThread = { [weak self] threadID in
            self?.openThread(id: threadID)
        }
        watchFinishedReplies()
        watchSleepingChats()
    }

    var currentThread: ChatThread? {
        guard let currentThreadID else { return nil }
        return threads.first { $0.id == currentThreadID }
            ?? archivedOpenThread.flatMap { $0.id == currentThreadID ? $0 : nil }
    }

    /// Whether the open chat has a reply in progress that this device writes
    /// or follows, wherever it was started.
    var isGenerating: Bool {
        guard let currentThreadID else { return false }
        return replies.values.contains { $0.threadID == currentThreadID }
    }

    /// Whether there is something to chat with: a cloud model, or a model
    /// loaded on the server.
    var hasModel: Bool { cloudModel != nil || status?.hasModel == true }

    var activeModelTitle: String {
        if let cloudModel { return cloudModel.title }
        guard let status, status.hasModel else { return "Select model" }
        if let answering = answeringLoadedModel { return title(of: answering) }
        if let match = models.first(where: { status.isServing($0) }) { return match.displayName }
        return status.title
    }

    /// Compact name for the top bar.
    var activeModelShortTitle: String { InferenceStatus.trimSuffix(activeModelTitle) }

    var canSearchWeb: Bool {
        if let cloudModel { return cloudModel.supportsStudioTools }
        return status?.supportsTools ?? false
    }

    var canAttachImages: Bool {
        if let cloudModel { return cloudModel.supportsVision }
        return status?.isVision ?? false
    }

    var reasoningControls: ReasoningControls? {
        if let cloudModel {
            guard let reasoning = cloudModel.reasoning else { return nil }
            return ReasoningControls(
                showsToggle: reasoning.canTurnOff,
                alwaysOn: !reasoning.canTurnOff,
                levels: reasoning.levels,
                defaultLevel: reasoning.defaultEffort
            )
        }
        guard let status, status.supportsReasoning else { return nil }
        let effortOnly = status.reasoningStyle == "reasoning_effort"
        let takesEffort = effortOnly || status.reasoningStyle == "enable_thinking_effort"
        // A server that names no levels gets the web app's Low / Medium / High.
        let levels = status.reasoningEffortLevels.filter { $0 != "none" }
        return ReasoningControls(
            showsToggle: !status.reasoningAlwaysOn && !effortOnly,
            alwaysOn: status.reasoningAlwaysOn || effortOnly,
            levels: takesEffort ? (levels.isEmpty ? ["low", "medium", "high"] : levels) : [],
            defaultLevel: status.reasoningEffortDefault
        )
    }

    // MARK: Lifecycle

    /// Loads everything the chat screen needs. Throws only errors that mean the
    /// session itself is unusable, so the caller can route to login.
    func start() async throws {
        let statusJSON = try await api.send("GET", "/api/inference/status")
        status = InferenceStatus(json: statusJSON)
        // A model kept loaded with none active (the active one was unloaded
        // beside it) answers, and a choice kept across a reconnect still
        // does; its own status is read for it.
        if settleLoadedChoice() || loadedChoice != nil { await refreshStatus() }
        cloudModel = CloudModel.restore().flatMap(OnDeviceModels.current)
        // Not waited for: the server's first read of these imports the
        // image and video stacks, which can take many seconds.
        Task { await refreshMediaModels() }
        Task { await refreshComputerUse() }
        // Hidden before the list loads; deleted once the account is known.
        temporaryThreadIDs.formUnion(TemporaryChats.all)
        Task { await restoreTemporaryChats() }
        // The server and account the chat to reopen is kept under.
        async let scope = temporaryChatScope()
        async let threads: Void = refreshThreads()
        async let models = refreshModels()
        async let connections: Void = refreshConnections()
        async let chatSettings: Void = refreshChatSettings()
        async let mcpServers: Void = refreshMCPServers()
        _ = await (threads, models, connections, chatSettings, mcpServers, scope)
    }

    func reset() {
        // The account's audio stops, with its lock-screen card.
        ReplySpeaker.shared.stop()
        ReplyAudioPlayer.shared.stop()
        abandonAllReplies()
        SandboxFileDownloads.discardAll()
        KnowledgeDocumentDownloads.discardAll()
        runFieldsRefused = []
        rewindUnsupported = false
        rewindUndo = nil
        draftRewriteUndo = nil
        messageLoadTask?.cancel()
        loadPollTask?.cancel()
        threads = []
        messages = []
        clearVersions()
        branchHeads.clear()
        currentThreadID = nil
        isLoadingMessages = false
        messagesLoadFailed = false
        status = nil
        models = []
        connections = []
        savedConnections = nil
        modelFavorites = nil
        providerTraits = [:]
        cloudModel = nil
        CloudModel.persist(nil)
        // Downloaded models stay on the device; only memory is given back.
        LlamaOnDeviceEngine.unload()
        loadedChoice = nil
        loadProgress = nil
        decidedApprovals = []
        pendingTitleThreads = []
        deletedThreadIDs = []
        unsyncedThreadIDs = []
        temporaryThreadIDs = []
        startingTemporaryChat = nil
        temporaryScope = nil
        unsavedMessages = [:]
        partlySavedReplyIDs = []
        resetPins()
        sidebarSections = SidebarSections()
        projects = []
        newChatProjectID = nil
        newChatSectionID = nil
        sectionsAwaitingChats = [:]
        archivedOpenThread = nil
        hasProjects = false
        clearUnread()
        resetSleep()
        deletesChatFilesByDefault = false
        showsResponseModel = false
        characterChatIDs = []
        castlessChatIDs = []
        accountMemoryOn = nil
        autoTitle = false
        accountChatDefaults = AccountChatDefaults()
        accountSettings = AccountSettings()
        settingsWrites.reset()
        compaction.reset()
        modelHint = nil
        swapConfirmation = nil
        notifications.removeAll()
        search.reset()
        resetTools()
        returnAllFollowUps()
        resetResearch()
        banner = nil
        // Signed out or another server: the widgets keep none of its models.
        shareModelChoices()
    }

    /// Cheap refresh when the app returns to the foreground, or after the web
    /// app was used inside it.
    func refreshOnForeground() async {
        resumeReplies()
        await refreshStatus()
        // First, so a chat whose creation failed is in the list read next.
        await saveUnsavedMessages()
        await refreshThreads()
        await refreshConnections()
        await refreshChatSettings()
        await refreshMCPServers()
        Task { await refreshMediaModels() }
        Task { await refreshComputerUse() }
        // A chat with a reply followed here is kept current by its follower;
        // any other open chat is read again, which also picks up a reply
        // started on another device.
        if let currentThreadID, !isLoadingMessages, !isGenerating,
           !unsyncedThreadIDs.contains(currentThreadID) {
            await reloadMessages(for: currentThreadID, showSpinner: false)
        }
        if let currentThreadID { await refreshSettings(ofThread: currentThreadID) }
        await refreshAccountMemory()
        await restoreTemporaryChats()
    }

    // MARK: Threads

    func refreshThreads() async {
        isLoadingThreads = threads.isEmpty
        defer { isLoadingThreads = false }
        // Pins, sections and character chats are not part of the thread
        // list, so they are read alongside it.
        async let pins: Void = loadPins()
        async let layout: Void = loadListLayout()
        // Chats scheduled tasks wrote since the last look are marked unread.
        async let scheduledRuns = finishedScheduledRuns()
        do {
            let json = try await api.send(
                "GET", "/api/chat/threads",
                query: [URLQueryItem(name: "include_archived", value: "false")]
            )
            noteSleepSupport(in: json["threads"].array)
            let listed = json["threads"].array
                .compactMap(ChatThread.init(json:))
                .filter { !$0.archived && !deletedThreadIDs.contains($0.id) }
            // A chat whose creation is still on its way to the server is not
            // in the list yet; dropping it would orphan the open conversation.
            unsyncedThreadIDs.subtract(listed.map(\.id))
            let localOnly = threads.filter { unsyncedThreadIDs.contains($0.id) }
            threads = (localOnly + withKnownSettings(listed)).sorted { $0.updatedAt > $1.updatedAt }
            fileCreatedChats()
            forgetUnread(keeping: Set(threads.map(\.id)))
            // A chat whose notification was tapped before the list had loaded.
            if let id = pendingOpenThreadID {
                pendingOpenThreadID = nil
                if let thread = threads.first(where: { $0.id == id }), id != currentThreadID { open(thread) }
            }
        } catch {
            report(error)
        }
        await pins
        await layout
        markScheduledRunChats(await scheduledRuns)
        await refreshReplyingThreads()
    }

    func newChat() {
        leaveTemporaryChat()
        clearOpenChat()
        rememberNewChat()
    }

    private func clearOpenChat() {
        messageLoadTask?.cancel()
        currentThreadID = nil
        newChatProjectID = nil
        newChatSectionID = nil
        archivedOpenThread = nil
        messages = []
        clearVersions()
        isLoadingMessages = false
        messagesLoadFailed = false
        modelHint = nil
    }

    func open(_ thread: ChatThread) {
        markRead(rowOf: thread)
        guard thread.id != currentThreadID else {
            // Tapping the open chat again retries a history load that failed.
            retryLoadingMessages()
            return
        }
        leaveTemporaryChat()
        // A reply still coming in for the chat being left keeps going.
        messageLoadTask?.cancel()
        SandboxFileDownloads.discardAll()
        KnowledgeDocumentDownloads.discardAll()
        currentThreadID = thread.id
        newChatProjectID = nil
        newChatSectionID = nil
        messages = []
        clearVersions()
        messagesLoadFailed = false
        restoreModel(for: thread)
        messageLoadTask = Task { await reloadMessages(for: thread.id, showSpinner: true) }
    }

    /// Fetches the open chat's history again after a failed load.
    func retryLoadingMessages() {
        guard let currentThreadID, messagesLoadFailed, !isLoadingMessages else { return }
        messageLoadTask?.cancel()
        messageLoadTask = Task { await reloadMessages(for: currentThreadID, showSpinner: true) }
    }

    func reloadMessages(for threadID: String, showSpinner: Bool) async {
        if showSpinner { isLoadingMessages = true }
        defer { if currentThreadID == threadID { isLoadingMessages = false } }
        let changes = replyChanges[threadID]
        await saveUnsavedMessages(in: threadID)
        // Opening a chat also reads its own settings: sending waits for both,
        // so a reply never goes out with this device's values in their place.
        async let settingsRead: Void = showSpinner ? loadSettings(ofThread: threadID) : ()
        do {
            let json = try await api.send(
                "GET", "/api/chat/threads/\(Self.pathComponent(threadID))/messages"
            )
            let all = json["messages"].array.compactMap(ChatMessage.init(json:))
            try await settingsRead
            guard currentThreadID == threadID, !Task.isCancelled else { return }
            // A reply started or ended here while a background read was out:
            // the screen is newer than what was read.
            guard showSpinner || replyChanges[threadID] == changes else { return }
            showStored(all, threadID: threadID)
            messagesLoadFailed = false
            recoverReplies(in: all, threadID: threadID)
            refreshResearch(threadID: threadID, messages: all)
        } catch {
            guard currentThreadID == threadID, !Task.isCancelled else { return }
            // A background refresh leaves what is on screen alone.
            if showSpinner { messagesLoadFailed = true }
            report(error)
        }
    }

    func rename(_ thread: ChatThread, to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = threads.firstIndex(where: { $0.id == thread.id }) else { return }
        let previous = threads[index].title
        threads[index].title = trimmed
        pendingTitleThreads.remove(thread.id)
        do {
            try await api.send(
                "PATCH", "/api/chat/threads/\(Self.pathComponent(thread.id))",
                body: ["title": trimmed]
            )
        } catch {
            if let index = threads.firstIndex(where: { $0.id == thread.id }) {
                threads[index].title = previous
            }
            report(error)
        }
    }

    /// Hides a chat from the list; Settings › Archived chats restores it.
    func archive(_ thread: ChatThread) async {
        await archive([thread])
    }

    /// Hides chats from the list at once. The server has no bulk archive, so
    /// each is written on its own, as the web app does; any it refuses come back.
    func archive(_ chosen: [ChatThread]) async {
        let ids = Set(chosen.map(\.id))
        if let currentThreadID, ids.contains(currentThreadID) {
            clearOpenChat()
        }
        let removed = threads.filter { ids.contains($0.id) }
        threads.removeAll { ids.contains($0.id) }
        unsyncedThreadIDs.subtract(ids)
        var refused: [ChatThread] = []
        var failure: Error?
        // A sign-out or server change ends the loop: these chats are not its.
        let session = self.session
        for thread in removed where session == self.session {
            do {
                try await api.send(
                    "PATCH", "/api/chat/threads/\(Self.pathComponent(thread.id))",
                    body: ["archived": true]
                )
            } catch {
                refused.append(thread)
                failure = error
            }
        }
        if let failure, session == self.session {
            // A list read meanwhile may already have them back.
            let listed = Set(threads.map(\.id))
            threads = (threads + refused.filter { !listed.contains($0.id) }).sorted { $0.updatedAt > $1.updatedAt }
            report(failure)
        }
    }

    /// Chats hidden with Archive, newest first.
    func archivedThreads() async -> [ChatThread] {
        do {
            let json = try await api.send(
                "GET", "/api/chat/threads",
                query: [URLQueryItem(name: "include_archived", value: "true")]
            )
            return json["threads"].array
                .compactMap(ChatThread.init(json:))
                .filter { $0.archived && !temporaryThreadIDs.contains($0.id) }
                .sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            report(error)
            return []
        }
    }

    /// Puts archived chats back in the list. The server has no bulk
    /// unarchive, so each is written on its own; returns the ids it took.
    func unarchive(_ chosen: [ChatThread]) async -> Set<String> {
        var restored = Set<String>()
        var failure: Error?
        let session = self.session
        for thread in chosen where session == self.session {
            do {
                try await api.send(
                    "PATCH", "/api/chat/threads/\(Self.pathComponent(thread.id))",
                    body: ["archived": false]
                )
                restored.insert(thread.id)
            } catch {
                failure = error
            }
        }
        guard session == self.session else { return restored }
        if !restored.isEmpty { await refreshThreads() }
        if let failure { report(failure) }
        return restored
    }

    /// Returns whether the chat was deleted on the server. `deletingFiles`
    /// also removes the chat's own sandbox folder, as the web app offers.
    @discardableResult
    func delete(_ thread: ChatThread, deletingFiles: Bool = false) async -> Bool {
        await delete([thread], deletingFiles: deletingFiles)
    }

    /// Deletes chats in one request, as the web app does for a selection.
    @discardableResult
    func delete(_ chosen: [ChatThread], deletingFiles: Bool = false) async -> Bool {
        let ids = chosen.map(\.id)
        let idSet = Set(ids)
        // Marked first, so a reply still streaming into these chats is
        // dropped rather than saved into a thread that is about to be gone.
        deletedThreadIDs.formUnion(idSet)
        unsyncedThreadIDs.subtract(idSet)
        // The server stops the chats' replies when it deletes them.
        for id in ids { abandonReplies(in: id) }
        if let currentThreadID, idSet.contains(currentThreadID) {
            clearOpenChat()
        }
        let snapshot = threads
        threads.removeAll { idSet.contains($0.id) }
        do {
            try await api.send(
                "DELETE", "/api/chat/threads",
                body: ["ids": ids, "delete_files": deletingFiles]
            )
            unsavedMessages = unsavedMessages.filter { !idSet.contains($0.value.threadID) }
            for id in ids {
                drafts.remove(for: id)
                compaction.forget(id)
                _ = followUps.take(id)
                branchHeads.remove(for: id)
            }
            forgetUnread(keeping: unreadThreadIDs.subtracting(idSet))
            forgetTemporaryChats(idSet)
            return true
        } catch {
            deletedThreadIDs.subtract(idSet)
            threads = snapshot
            report(error)
            return false
        }
    }

    // MARK: Models

    /// `quietly` is the periodic read: it shows no error, and gives way to
    /// any other read or load that changed the status meanwhile.
    func refreshStatus(quietly: Bool = false) async {
        do {
            // With several models loaded, the status of the chosen one: its
            // context window, vision, thinking and tools.
            let choice = loadedChoice
            let before = status
            let session = self.session
            let query = choice.map { [URLQueryItem(name: "model", value: $0.checkpoint)] } ?? []
            let fresh = InferenceStatus(json: try await api.send("GET", "/api/inference/status", query: query))
            // Another model was chosen meanwhile; its own read follows.
            guard choice == loadedChoice else { return }
            if quietly, session != self.session || status != before || loadProgress != nil { return }
            if status != fresh { status = fresh }
            if settleLoadedChoice() { await refreshStatus(quietly: quietly) }
        } catch {
            if !quietly { report(error) }
        }
    }

    /// Returns an error message when the list could not be fetched.
    @discardableResult
    func refreshModels() async -> String? {
        // Studio's own fine-tunes and exports, which the local scan leaves
        // out. Quiet on failure: an older server simply lists none.
        async let trained = try? api.send("GET", "/api/hub/unsloth-models", timeout: 90)
        let session = self.session
        do {
            let json = try await api.send("GET", "/api/hub/local", timeout: 90)
            var seen = Set<String>()
            // A fine-tune a scan folder also finds is listed once, as a fine-tune.
            models = (((await trained)?["models"].array ?? []) + json["models"].array)
                .compactMap(LocalModel.init(json:))
                .filter { seen.insert($0.loadID).inserted }
                .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            if session == self.session { shareModelChoices() }
            return nil
        } catch {
            return report(error)
        }
    }

    /// Downloaded quantizations of a GGUF repo, smallest first.
    func downloadedVariants(of model: LocalModel) async -> [GGUFVariant] {
        do {
            let json = try await api.send(
                "GET", "/api/hub/gguf-variants",
                query: [URLQueryItem(name: "repo_id", value: model.loadID)],
                timeout: 90
            )
            return json["variants"].array.compactMap { item -> GGUFVariant? in
                guard item["downloaded"].bool == true, let quant = item["quant"].string else { return nil }
                return GGUFVariant(quant: quant, sizeBytes: Int64(item["size_bytes"].double ?? 0))
            }.sorted { $0.sizeBytes < $1.sizeBytes }
        } catch {
            report(error)
            return []
        }
    }

    /// The open chat's reply is being written by the server's own model,
    /// whatever model is selected for the next message.
    private var openReplyIsLocal: Bool {
        guard let currentThreadID,
              let reply = replies.values.first(where: { $0.threadID == currentThreadID }) else { return false }
        guard let provider = reply.message.modelStamp?.providerType else { return cloudModel == nil }
        return provider == "local"
    }

    /// Returns an error message when the model did not load. The server
    /// refuses while other chats are writing replies on the current model;
    /// that is offered as a confirmation, and `stoppingReplies` retries
    /// with those replies stopped. `options` replaces the saved context
    /// length and KV cache type for this load.
    @discardableResult
    func load(
        _ model: LocalModel, variant: String? = nil, options: LoadOptions? = nil, stoppingReplies: Bool = false
    ) async -> String? {
        guard loadProgress == nil else { return nil }
        let threadID = currentThreadID
        let session = self.session
        // The open chat's reply is one the server asks about, so it is
        // stopped only once stopping replies was confirmed.
        if stoppingReplies, openReplyIsLocal { stop() }
        let progress = ModelLoadProgress(loadID: model.loadID, displayName: model.displayName)
        loadProgress = progress
        startLoadPolling()
        defer {
            if session == self.session {
                loadPollTask?.cancel()
                loadProgress = nil
                loadRequest = nil
            }
        }

        var failure: String?
        var cancelled = false
        // The model's saved launch settings (context length, placement and
        // so on) apply, as when it is loaded from the web app.
        var body: [String: Any] = ["model_path": model.loadID, "use_saved_settings": true]
        if let variant { body["gguf_variant"] = variant }
        // As the web app's Hub sends it for an adapter row.
        if model.isAdapter { body["is_lora"] = true }
        // As the web app sends it while the server keeps several models
        // loaded: the model is added beside the others instead of replacing them.
        if keepsModelsLoaded == true { body["alongside"] = true }
        if let options { body.merge(options.requestFields) { _, chosen in chosen } }
        if stoppingReplies { body["force_cancel_active"] = true }
        // As the web app sends it: Cancel names this attempt. An older server ignores it.
        body["load_request_id"] = progress.requestID
        do {
            // Loads can take minutes for large models on a cold disk.
            let request = Task { try await api.send("POST", "/api/inference/load", body: body, timeout: 1800) }
            loadRequest = request
            let json = try await request.value
            // Signed out or moved to another server meanwhile.
            guard session == self.session else { return nil }
            // The server pads long loads and reports late failures inside a 200.
            let deferred = json["_deferred_error"]
            if !deferred.isNull {
                let detail = deferred["detail"].string ?? deferred["detail"]["message"].string ?? "The model failed to load."
                throw APIError.server(status: deferred["status_code"].int ?? 500, message: detail)
            }
            // A model loaded on the server replaces a cloud selection, and
            // answers from now on even when others stay loaded.
            selectCloudModel(nil)
            loadedChoice = nil
            Haptics.success()
        } catch {
            guard session == self.session else { return nil }
            if loadProgress?.isCancelling == true {
                // Stopped from Cancel: the server answers "Model load cancelled".
                cancelled = true
            } else if !stoppingReplies, let running = Self.repliesBlockingSwap(error) {
                Haptics.warning()
                swapConfirmation = ModelSwapConfirmation(
                    action: .load(model, variant: variant, options: options), running: running
                )
            } else {
                Haptics.warning()
                failure = report(error)
            }
        }
        await refreshStatus()
        // Whether an image model can swap in depends on the chat model.
        Task { await refreshMediaModels() }
        guard session == self.session, !cancelled else { return nil }
        if failure == nil { await answer(with: model, variant: variant) }
        if failure == nil, let threadID, status?.isServing(model) == true { rememberModel(inThread: threadID) }
        return failure
    }

    /// Stops the load in progress, as the web app's Cancel does: the server
    /// stops this attempt only, never a model already loaded. Returns an
    /// error message when the server could not be asked.
    @discardableResult
    func cancelLoad() async -> String? {
        guard var progress = loadProgress, !progress.isCancelling else { return nil }
        let session = self.session
        progress.isCancelling = true
        loadProgress = progress
        do {
            // Not forced: chats on the model already loaded keep their replies.
            try await api.send(
                "POST", "/api/inference/unload",
                body: ["model_path": progress.loadID, "cancel_load_request_id": progress.requestID],
                timeout: 120
            )
        } catch {
            guard session == self.session, loadProgress?.requestID == progress.requestID else { return nil }
            loadProgress?.isCancelling = false
            return report(error)
        }
        // An older server may keep the load request open; the phone stops waiting for it.
        if loadProgress?.requestID == progress.requestID { loadRequest?.cancel() }
        return nil
    }

    /// Returns an error message when the model could not be unloaded.
    /// `loaded` names one of several models kept loaded; `nil` is the
    /// model the status describes.
    @discardableResult
    func unloadActiveModel(_ loaded: LoadedModel? = nil, stoppingReplies: Bool = false) async -> String? {
        guard let status, let path = loaded?.checkpoint ?? status.modelIdentifier ?? status.activeModel else { return nil }
        let session = self.session
        // The open chat's reply is stopped only when it comes from this model.
        let answers = loaded.map { $0.isSame(as: answeringLoadedModel ?? $0) } ?? true
        if stoppingReplies, answers, openReplyIsLocal { stop() }
        var failure: String?
        var body: [String: Any] = ["model_path": path]
        if stoppingReplies { body["force_cancel_active"] = true }
        do {
            try await api.send("POST", "/api/inference/unload", body: body, timeout: 120)
        } catch {
            guard session == self.session else { return nil }
            if !stoppingReplies, let running = Self.repliesBlockingSwap(error) {
                let name = loaded.map(title(of:)) ?? models.first(where: { status.isServing($0) })?.displayName ?? status.title
                swapConfirmation = ModelSwapConfirmation(action: .unload(loaded), running: running, modelName: name)
            } else {
                failure = report(error)
            }
        }
        await refreshStatus()
        return failure
    }

    private func startLoadPolling() {
        loadPollTask?.cancel()
        loadPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, !Task.isCancelled else { return }
                guard let json = try? await self.api.send(
                    "GET", "/api/inference/load-progress", timeout: 15
                ) else { continue }
                guard !Task.isCancelled, var progress = self.loadProgress else { return }
                progress.record(
                    phase: json["phase"].string, loaded: json["bytes_loaded"].double,
                    total: json["bytes_total"].double, at: Date.timeIntervalSinceReferenceDate
                )
                if let fraction = json["fraction"].double, (json["bytes_total"].double ?? 0) > 0 {
                    progress.fraction = min(max(fraction, 0), 1)
                }
                self.loadProgress = progress
            }
        }
    }

    // MARK: Cloud models

    /// Lists the connections saved on the server. Quiet on failure: a server
    /// without connections support simply offers none.
    func refreshConnections() async {
        let session = self.session
        async let listed = try? api.send("GET", "/api/providers/")
        async let registry = try? api.send(
            "GET", "/api/providers/registry",
            query: [URLQueryItem(name: "include_hidden", value: "true")]
        )
        let (list, types) = await (listed, registry)

        if let types {
            var traits: [String: ProviderTraits] = [:]
            for entry in types.array {
                if let type = entry["provider_type"].string { traits[type] = ProviderTraits(json: entry) }
            }
            if !traits.isEmpty { providerTraits = traits }
        }
        guard let list else { return }
        let saved = list.array.compactMap(ProviderConnection.init(json:))
        savedConnections = saved
        connections = saved
            .filter { $0.isEnabled && !$0.models.isEmpty }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if session == self.session { shareModelChoices() }

        // A selection whose connection or model was removed on the server is dropped.
        if let chosen = cloudModel, !chosen.isOnDevice,
           !connections.contains(where: { $0.id == chosen.providerID && $0.models.contains(chosen.modelID) }) {
            selectCloudModel(nil)
        }
        // A connection moved to another address or API may gain or lose the
        // provider's own code sandbox.
        if var chosen = cloudModel, !chosen.isOnDevice, let connection = connections.first(where: { $0.id == chosen.providerID }),
           chosen.baseURL != connection.baseURL || chosen.apiType != connection.apiType {
            chosen.baseURL = connection.baseURL
            chosen.apiType = connection.apiType
            selectCloudModel(chosen)
        }
        // Rules or the connection's reasoning contract may have changed since it was chosen.
        if let chosen = cloudModel, !chosen.isOnDevice { Task { await loadReasoningOptions(for: chosen) } }
    }

    func isSelected(_ modelID: String, in connection: ProviderConnection) -> Bool {
        cloudModel?.providerID == connection.id && cloudModel?.modelID == modelID
    }

    /// Chats with a cloud model from now on. The model loaded on the server
    /// stays loaded; it is simply not the one answering.
    func select(_ modelID: String, in connection: ProviderConnection) {
        stop()
        adoptCloudModel(modelID, in: connection)
        // As in the web app, a Kimi model starts thinking rather than searching.
        turnSearchOffForThinking()
        Haptics.success()
        if let currentThreadID { rememberModel(inThread: currentThreadID) }
    }

    /// Makes a connection's model the one that answers.
    func adoptCloudModel(_ modelID: String, in connection: ProviderConnection) {
        let traits = providerTraits[connection.providerType] ?? ProviderTraits()
        let model = CloudModel(
            providerID: connection.id,
            providerType: connection.providerType,
            providerName: connection.name,
            modelID: modelID,
            supportsVision: traits.supportsVision,
            supportsStudioTools: traits.supportsStudioTools,
            baseURL: connection.baseURL,
            apiType: connection.apiType
        )
        selectCloudModel(model)
        Task {
            await loadReasoningOptions(for: model)
            await loadCloudContextWindow()
        }
    }

    /// Goes back to the model loaded on the server.
    func useServerModel() {
        guard cloudModel != nil else { return }
        stop()
        selectCloudModel(nil)
        if let currentThreadID { rememberModel(inThread: currentThreadID) }
    }

    func selectCloudModel(_ model: CloudModel?) {
        cloudModel = model
        // A downloaded model is let go once another is chosen.
        LlamaOnDeviceEngine.unload(unless: model?.id)
        if !canEditImages { imageEdit = nil }
        CloudModel.persist(model)
    }

    // MARK: Sending

    var canSend: Bool {
        !isGenerating && loadProgress == nil && !isLoadingMessages && !messagesLoadFailed
            && !openChatIsCharacterChat && !openChatIsResearching && startingTemporaryChat == nil
            && !openChatIsArchived
    }

    /// Returns whether the message was accepted, so the composer keeps the
    /// draft when it was not.
    @discardableResult
    func send(
        text: String, images: [PendingImage] = [], documents: [MessageAttachment] = [],
        imageEdit: ImageEditReference? = nil
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !(trimmed.isEmpty && images.isEmpty && documents.isEmpty) else { return false }
        guard hasModel else {
            banner = "Choose a model first — tap the model name at the top."
            return false
        }
        if let problem = onDeviceProblem {
            banner = problem
            return false
        }
        // The chat's images go out again; a chat gone from the list (see
        // below) is followed by a new one without them.
        guard !refusesImages(in: currentThread == nil ? [] : messages), !refusesAudio(documents),
              !refusesVideo(documents) else { return false }
        drafts.remove(for: currentThreadID)

        // The open chat can vanish from the list (deleted or archived on
        // another device). What follows is then a new chat, not a
        // continuation of that one.
        let existing = currentThread
        if existing == nil, currentThreadID != nil { clearOpenChat() }
        dropUnsavedReplies()

        let thread: ChatThread
        if let existing {
            thread = existing
        } else {
            var created = ChatThread(modelID: modelRecord?.id ?? "")
            created.modelGgufVariant = modelRecord?.variant
            // Like the web app, a new chat keeps what it started with.
            created.settings = newChatSnapshot()
            created.title = Self.provisionalTitle(from: trimmed)
            // A chat started in a project belongs to it from the first message.
            created.projectID = project(id: newChatProjectID)?.id
            newChatProjectID = nil
            threads.insert(created, at: 0)
            currentThreadID = created.id
            pendingTitleThreads.insert(created.id)
            unsyncedThreadIDs.insert(created.id)
            thread = created
            // A chat started from a section's menu joins it with its first
            // message, as in the web app, once the server has the chat.
            if let sectionID = newChatSectionID {
                newChatSectionID = nil
                sectionsAwaitingChats[created.id] = sectionID
            }
        }

        var user = ChatMessage(
            threadID: thread.id,
            parentID: messages.last?.id,
            role: .user,
            parts: trimmed.isEmpty ? [] : [.text(trimmed)],
            createdAt: Self.stamp(after: messages.last)
        )
        user.attachments = images.map(\.attachment) + documents
        messages.append(user)

        startGeneration(thread: thread, unsavedUserMessage: user, imageEdit: imageEdit)
        return true
    }

    /// Replaces the last assistant reply with a fresh one. The old reply stays
    /// on the server as a sibling branch, as it does in the web UI.
    func regenerate() {
        guard canSend, hasModel, let thread = currentThread, let last = messages.last,
              !refusesImages(in: messages),
              !refusesAudio(messages.last { $0.role == .user }?.attachments ?? []),
              !refusesVideo(messages.last { $0.role == .user }?.attachments ?? []) else { return }
        // A question left without a reply (stopped or failed before any
        // text arrived) is answered again as it stands.
        if last.role == .user {
            startGeneration(thread: thread, unsavedUserMessage: nil)
            return
        }
        guard last.role == .assistant else { return }
        messages.removeLast()
        guard messages.last?.role == .user else {
            messages.append(last)
            return
        }
        startGeneration(thread: thread, unsavedUserMessage: nil)
    }

    /// Replaces an earlier reply, and everything after it, with a fresh reply
    /// to the same question. The old reply and the turns after it stay on the
    /// server as another branch.
    func regenerate(reply: ChatMessage) {
        guard canSend, hasModel, let thread = currentThread, reply.role == .assistant,
              let index = messages.firstIndex(where: { $0.id == reply.id }),
              index > 0, messages[index - 1].role == .user,
              !refusesImages(in: Array(messages[..<index])), !refusesAudio(messages[index - 1].attachments),
              !refusesVideo(messages[index - 1].attachments) else { return }
        messages.removeSubrange(index...)
        startGeneration(thread: thread, unsavedUserMessage: nil)
    }

    /// Replaces a sent message with an edited copy and answers it again. The
    /// original turn and its replies stay on the server as another branch.
    /// `parts` are the original's other parts still kept, and `attachments`
    /// the edit's, as in the web app's edit composer. Returns whether the
    /// edit was accepted.
    @discardableResult
    func resend(
        editing original: ChatMessage, text: String, parts: [MessagePart], attachments: [MessageAttachment]
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, hasModel, let thread = currentThread,
              let index = messages.firstIndex(where: { $0.id == original.id }) else { return false }
        // The edit is a version of the original, so it shares the original's
        // parent, which can be a system row that is not shown. Chats saved
        // before parent links existed have the parent the tree infers.
        let tree = MessageTree(Array(records.values))
        let parentID = tree.contains(original.id)
            ? tree.parent(of: original.id) : (index > 0 ? messages[index - 1].id : nil)
        let previous = parentID.flatMap { records[$0] } ?? (index > 0 ? messages[index - 1] : nil)
        var edited = ChatMessage(
            threadID: thread.id,
            parentID: parentID,
            role: .user,
            parts: (trimmed.isEmpty ? [] : [.text(trimmed)]) + parts,
            createdAt: Self.stamp(after: previous)
        )
        edited.attachments = attachments
        guard !(edited.isEmpty && attachments.isEmpty),
              !refusesImages(in: Array(messages[..<index]) + [edited]), !refusesAudio(attachments),
              !refusesVideo(attachments) else { return false }
        messages.removeSubrange(index...)
        messages.append(edited)
        startGeneration(thread: thread, unsavedUserMessage: edited)
        return true
    }

    /// A reply that failed before producing anything stays on screen to show
    /// its error but was never saved, so it must not become a parent.
    private func dropUnsavedReplies() {
        while let last = messages.last, last.role == .assistant, unsavedReplyIDs.contains(last.id) {
            messages.removeLast()
        }
    }

    /// Every turn's images go out with the conversation, and a model that
    /// cannot read them refuses the whole request. As in the web app, the
    /// turn is not sent; returns whether it was refused.
    func refusesImages(in history: [ChatMessage]) -> Bool {
        guard !canAttachImages,
              history.contains(where: { $0.role == .user && !$0.imageSources.isEmpty }) else { return false }
        banner = "This chat has images that \(activeModelShortTitle) can't read. "
            + "Choose a vision model or start a new chat."
        return true
    }

    /// A timestamp after `previous`. A question and its reply are created in
    /// the same instant; stored to the millisecond, they must still differ.
    static func stamp(after previous: ChatMessage?) -> Date {
        let now = Date()
        guard let previous else { return now }
        return max(now, previous.createdAt.addingTimeInterval(0.001))
    }

    /// Allows or denies a tool call that is waiting for approval. `always`
    /// also allows later calls of the same tool in this chat, until the app
    /// quits, once the server has taken this answer; for a computer-use call
    /// it adds the one app the call asks about to the account's
    /// always-allowed apps, as the web app does.
    func decide(_ call: ToolCall, allow: Bool, always: Bool = false) {
        guard let approvalID = call.approvalID, decidedApprovals.insert(approvalID).inserted else { return }
        let threadID = currentThreadID
        let session = self.session
        Task { [api] in
            do {
                try await api.send(
                    "POST", "/api/inference/tool-confirm",
                    body: ["approval_id": approvalID, "decision": allow ? "allow" : "deny"],
                    timeout: 20
                )
                guard session == self.session else { return }
                if always, allow, let threadID, call.imageDisclosure == nil, call.name != "computer" {
                    self.tools.alwaysAllowed[threadID, default: []].insert(call.name)
                    // Other calls of the tool already waiting are answered too.
                    if let last = self.messages.last { self.allowRemembered(in: last) }
                }
                if always, allow, call.name == "computer", call.imageDisclosure == nil, let app = call.computerUseApp {
                    // The call is allowed either way; a failed save only means the app asks again.
                    _ = try? await api.send("POST", "/api/computer-use/allowed-apps", body: ["name": app], timeout: 20)
                }
            } catch APIError.server(status: 404, message: _) {
                // Answered elsewhere, timed out, or the reply ended: the
                // server is no longer waiting, so there is nothing to ask.
            } catch {
                guard session == self.session else { return }
                self.decidedApprovals.remove(approvalID)
                self.report(error)
            }
        }
    }

    private func startGeneration(
        thread: ChatThread, unsavedUserMessage: ChatMessage?, imageEdit: ImageEditReference? = nil
    ) {
        if unsavedUserMessage != nil { forgetSleep(rowOf: thread) }
        // The chat reopens with the model that answered last, on every device.
        rememberModel(inThread: thread.id)
        let history = messages
        var assistant = ChatMessage(
            threadID: thread.id, parentID: history.last?.id, role: .assistant, parts: [],
            createdAt: Self.stamp(after: history.last)
        )
        assistant.isStreaming = true
        assistant.modelStamp = currentModelStamp
        messages.append(assistant)
        streamTick += 1
        adoptShownMessages()

        // One id names the reply everywhere: the server run, and the cancel
        // id of a live stream when the reply cannot run on the server.
        let runID = UUID().uuidString.lowercased()
        let reply = ReplyFollower(
            threadID: thread.id, runID: runID, message: assistant, history: history, startedHere: true
        )
        reply.modelID = modelRecord?.id
        reply.modelVariant = modelRecord?.variant
        // Noted first, so the request below offers the hand-off.
        noteResearchHandoff(runID: runID, threadID: thread.id)
        let request = ReplyRequest(
            thread: thread,
            unsavedUserMessage: unsavedUserMessage,
            userMessageID: history.last?.id ?? "",
            // Built again once what the server adds to the reply has been
            // read (see produceReply).
            payload: completionPayload(history: history, cancelID: runID, threadID: thread.id, imageEdit: imageEdit),
            // Photos, audio clips and videos in this turn go out on the live
            // stream, as in the web app.
            carriesImages: !(history.last?.imageSources.isEmpty ?? true) || !(history.last?.audioClips.isEmpty ?? true)
                || !(history.last?.videoClips.isEmpty ?? true),
            firstQuestion: history.first { $0.role == .user }?.text,
            imageEdit: imageEdit
        )
        register(reply)
        reply.task = Task { [weak self] in
            await self?.produceReply(reply, request: request)
            await self?.startHandedOffResearch(reply)
        }
    }

    /// Puts a newer copy of a message on screen if it is shown. Returns
    /// whether it was.
    @discardableResult
    func showUpdate(_ message: ChatMessage) -> Bool {
        if message.threadID == currentThreadID, records[message.id] != nil { records[message.id] = message }
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return false }
        if messages[index] != message {
            messages[index] = message
            streamTick += 1
        }
        return true
    }

    /// Takes a reply off the screen that ended without anything to keep.
    func removeShown(_ messageID: String) {
        let recorded = records.removeValue(forKey: messageID) != nil
        if let index = messages.firstIndex(where: { $0.id == messageID }) {
            messages.remove(at: index)
            streamTick += 1
        }
        if recorded { refreshVersions() }
    }

    // MARK: Streaming

    struct StreamOutcome {
        var cancelled = false
        var error: Error?
    }

    /// Streams one reply over a live connection, the path for replies the
    /// server cannot run on its own. Mirrors progress into `messages` while
    /// the reply is on screen, and returns the finished message either way.
    func runStream(payload: [String: Any], reply: ReplyFollower) async -> (StreamOutcome, ChatMessage) {
        var outcome = StreamOutcome()
        let started = Date()

        // Tool and progress updates arrive as Unsloth control frames, sent only on request.
        let headers = ["X-Unsloth-Events": "1"]

        do {
            for try await event in completionEvents(payload, headers: headers) {
                if event.data == "[DONE]" { break }
                guard let data = event.data.data(using: .utf8),
                      let chunk = try? JSONValue(data: data) else { continue }

                if !chunk["error"].isNull {
                    let message = chunk["error"]["message"].string ?? "The model stopped with an error."
                    throw APIError.server(status: 500, message: message)
                }
                reply.accumulator.consume(chunk)
                publish(reply)
            }
        } catch is CancellationError {
            outcome.cancelled = true
        } catch {
            outcome.error = error
        }
        if Task.isCancelled { outcome.cancelled = true }
        publish(reply, force: true)

        let accumulator = reply.accumulator
        let timings = accumulator.timings
        let stats = accumulator.stats(
            durationSeconds: Date().timeIntervalSince(started), cancelled: outcome.cancelled
        )

        var finished = reply.message
        finished.parts = accumulator.parts(final: true)
        if let seed = reply.continuation { finished.parts = seed.merged(finished.parts) }
        finished.isStreaming = false
        finished.activity = nil
        finished.liveTokensPerSecond = nil
        finished.stats = stats
        finished.serverTimings = timings.isNull ? nil : timings
        applyContextRecords(of: reply, to: &finished)
        if stats.finishReason == "cancelled" || stats.finishReason == "length" {
            finished.incompleteReason = stats.finishReason
        }
        if let error = outcome.error {
            finished.errorText = replyFailureText((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        return (outcome, finished)
    }

    // MARK: Request building

    func completionPayload(
        history: [ChatMessage], cancelID: String, threadID: String, imageEdit: ImageEditReference? = nil
    ) -> [String: Any] {
        var apiMessages: [[String: Any]] = []
        let resolved = resolvedSettings(for: threads.first { $0.id == threadID })
        let systemPrompt = systemMessage(resolved, threadID: threadID)
        if !systemPrompt.isEmpty {
            apiMessages.append(["role": "system", "content": systemPrompt])
        }

        // Pictures from earlier tool calls go back within the server's bound,
        // and only to a model that reads images.
        let history = ChatMessage.boundingToolImages(
            history,
            readsImages: canAttachImages,
            localMarkers: cloudModel == nil && status?.hasModel == true && status?.isGGUF == false,
            uncapped: cloudModel == nil && status?.isGGUF == true && accountChatDefaults.autoCompactEnabled
        )
        // Earlier thinking always goes back to the server's own model.
        let replaysReasoning = cloudModel.map { Self.replaysReasoning($0) || preservesThinking == true } ?? true
        // As in the web app, a reply with nothing for the model is left out
        // with the question it answered, so turns still alternate; the last
        // question stays.
        // The server refuses any picture for a local model that cannot read
        // them; a connection drops them itself.
        let replaysPictures = cloudModel != nil || canAttachImages
        let replays = history.map {
            $0.role == .assistant ? $0.replayTurns(reasoning: replaysReasoning, pictures: replaysPictures) : []
        }
        let abandoned = history.indices.map { history[$0].isAbandonedReplay(replays[$0]) }
        let lastKept = abandoned.lastIndex(of: false) ?? -1
        var kept: [Int] = []
        for index in history.indices {
            guard abandoned[index] else {
                kept.append(index)
                continue
            }
            if index < lastKept, let last = kept.last, history[last].role == .user { kept.removeLast() }
        }
        // With python running in Studio, attached files are copied into the
        // chat's sandbox and each one's text says where to find it.
        let pythonInStudio = codeToolNames(threadID: threadID).local.contains("python")
        let sandbox = pythonInStudio ? SandboxAttachments(messages: kept.map { history[$0] }) : SandboxAttachments()
        let replayedAudio = audioReplay(in: kept.map { history[$0] })
        let replayedVideo = videoReplay(in: kept.map { history[$0] })

        for index in kept {
            let message = history[index]
            switch message.role {
            case .user:
                // Documents travel as their stored text, which already carries
                // the file's label, joined the way the web app joins them.
                let documents = message.attachments.compactMap { attachment -> String? in
                    guard !attachment.isImage else { return nil }
                    let parts = [sandbox.note(for: attachment), attachment.text].compactMap { $0 }.filter { !$0.isEmpty }
                    return parts.isEmpty ? nil : parts.joined(separator: "\n")
                }
                let text = ([message.text] + documents).filter { !$0.isEmpty }.joined(separator: "\n")
                let images = message.imageSources
                let replayedClips = message.id == replayedAudio?.id ? replayedAudio?.clips ?? [] : []
                let replayedVideoURL = message.id == replayedVideo?.id ? replayedVideo?.url : nil
                if images.isEmpty, replayedClips.isEmpty, replayedVideoURL == nil {
                    // A turn of clips or a video alone is kept, its media going out apart.
                    guard !text.isEmpty || (cloudModel == nil && !message.audioClips.isEmpty)
                        || (canAttachVideo && !message.videoClips.isEmpty) else { continue }
                    apiMessages.append(["role": "user", "content": text])
                } else {
                    var parts: [[String: Any]] = []
                    if !text.isEmpty || images.isEmpty { parts.append(["type": "text", "text": text]) }
                    for source in images {
                        parts.append(["type": "image_url", "image_url": ["url": source]])
                    }
                    for clip in replayedClips {
                        parts.append(["type": "input_audio", "input_audio": ["data": clip], "studio_replay": true])
                    }
                    if let replayedVideoURL {
                        parts.append(["type": "video_url", "video_url": ["url": replayedVideoURL]])
                    }
                    apiMessages.append(["role": "user", "content": parts])
                }
            case .assistant:
                apiMessages += replays[index]
            case .system:
                continue
            }
        }
        // The picture being changed goes in just before the question, as in the web app.
        if let imageEdit {
            let question = apiMessages.lastIndex { $0["role"] as? String == "user" } ?? apiMessages.count
            apiMessages.insert(imageEdit.message, at: question)
        }

        var payload: [String: Any] = [
            "model": cloudModel?.modelID ?? chosenLoadedCheckpoint ?? status?.activeModel ?? "default",
            "messages": apiMessages,
            "stream": true,
            "stream_options": ["include_usage": true],
            "thread_id": threadID,
        ]
        // Names the turn whose file changes Rewind can put back; a
        // continuation answers the same question.
        if let question = history.last(where: { $0.role == .user }) {
            payload["user_message_id"] = question.id
        }
        // Calls the server's own tool loop made are marked as such, so the
        // server does not read them as a client's tool contract.
        let replayedCalls = kept.flatMap { history[$0].parts }.compactMap { part -> ToolCall? in
            // A skill-load card is never sent back, so it does not count.
            guard case .toolCall(let call) = part, call.name != "studio_load_skill", call.isReplayed else { return nil }
            return call
        }
        if !replayedCalls.isEmpty, replayedCalls.allSatisfy(\.isLocal) {
            payload["studio_tool_history"] = true
        }
        payload.merge(toolRequestFields(threadID: threadID, history: history)) { _, new in new }
        if !sandbox.entries.isEmpty { payload["sandbox_attachments"] = sandbox.payload }
        armResearch(&payload, cancelID: cancelID, threadID: threadID)
        // Sampling fields are omitted unless overridden, so the server applies
        // the model's own recommended defaults.
        applyRunSettings(resolved, to: &payload)
        applyCompactionRequest(to: &payload, runID: cancelID, threadID: threadID)
        applyVideoClip(history: history, to: &payload)

        if let cloudModel {
            payload.merge(cloudModel.routingFields) { _, new in new }
            // Search runs on the Studio server, not as the provider's own
            // hosted search. A request with only the provider's own tools
            // (no approval mode) is left to the provider.
            if payload["enable_tools"] as? Bool == true, payload["permission_mode"] != nil {
                payload["run_tools_locally"] = true
            }
            // The web app's fields for each style (chat-adapter.ts); none for a model that does not think.
            if let reasoning = cloudModel.reasoning, let thinking = thinkingChoice(resolved) {
                if !reasoning.takesEffort {
                    payload["thinking"] = ["type": thinking.on ? "enabled" : "disabled"]
                } else if !thinking.on {
                    payload["reasoning_effort"] = "none"
                } else if let effort = thinking.effort {
                    payload["reasoning_effort"] = effort
                }
            }
            if let preserve = preservesThinking { payload["preserve_thinking"] = preserve }
            return payload
        }

        payload["cancel_id"] = cancelID
        applyAudioClips(history: history, to: &payload)
        if let status, status.supportsReasoning, let thinking = thinkingChoice(resolved) {
            switch status.reasoningStyle {
            case "enable_thinking_effort":
                payload["enable_thinking"] = thinking.on
                if thinking.on, let effort = thinking.effort { payload["reasoning_effort"] = effort }
            case "reasoning_effort":
                if let effort = thinking.effort { payload["reasoning_effort"] = effort }
            default:
                payload["enable_thinking"] = thinking.on
            }
        }
        if let preserve = preservesThinking { payload["preserve_thinking"] = preserve }
        return payload
    }

    /// Whether earlier replies' thinking goes back to a cloud model whatever
    /// Preserve thinking says: to providers that want every reply back whole
    /// (MiniMax, DeepSeek, Kimi K3).
    private static func replaysReasoning(_ model: CloudModel) -> Bool {
        switch model.providerType {
        case "minimax", "deepseek": return true
        case "kimi":
            let id = model.modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return id.range(of: #"^kimi-k3(?:$|[.-])"#, options: .regularExpression) != nil
        default: return false
        }
    }

    // MARK: Persistence

    /// Saves a message, with any earlier one of its chat whose save failed.
    func saveMessage(_ message: ChatMessage) async {
        unsavedMessages[message.id] = message
        if let error = await saveUnsavedMessages(in: message.threadID) {
            report(error, prefix: "Couldn't save to chat history. ")
        }
    }

    /// Saves again the messages whose save failed, of one chat or of all,
    /// oldest first so a question goes before its reply; a chat whose
    /// creation failed is created first. Stops at the first that fails on
    /// the way and returns why; one the server refuses is let go.
    @discardableResult
    func saveUnsavedMessages(in threadID: String? = nil) async -> Error? {
        let session = self.session
        let pending = unsavedMessages.values
            .filter { threadID == nil || $0.threadID == threadID }
            .sorted { $0.createdAt < $1.createdAt }
        var failure: Error?
        for message in pending {
            guard session == self.session, unsavedMessages[message.id] == message,
                  !deletedThreadIDs.contains(message.threadID) else { continue }
            // Not cut short when the reply is stopped or the chat left:
            // history writes still matter.
            let save = Task { [api] in
                if self.unsyncedThreadIDs.contains(message.threadID),
                   let thread = self.threads.first(where: { $0.id == message.threadID }) {
                    _ = try await self.createOnServer(thread)
                    self.unsyncedThreadIDs.remove(message.threadID)
                    self.fileCreatedChats()
                }
                guard session == self.session else { return }
                _ = try await api.send(
                    "PUT",
                    "/api/chat/threads/\(Self.pathComponent(message.threadID))/messages/\(Self.pathComponent(message.id))",
                    body: message.storagePayload
                )
            }
            do {
                try await save.value
                guard session == self.session else { return nil }
                // A newer copy saved meanwhile stays until it is saved itself.
                if unsavedMessages[message.id] == message { unsavedMessages[message.id] = nil }
            } catch {
                guard session == self.session else { return nil }
                guard case APIError.server(let status, _) = error, (400..<500).contains(status),
                      status != 408, status != 429 else { return error }
                // Refused rather than lost on the way: another try would not help.
                unsavedMessages[message.id] = nil
                failure = error
            }
        }
        return failure
    }

    func touchThread(_ threadID: String) async {
        let now = Date()
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index].updatedAt = now
            let thread = threads.remove(at: index)
            threads.insert(thread, at: 0)
        }
        await persist {
            try await self.api.send(
                "PATCH", "/api/chat/threads/\(Self.pathComponent(threadID))",
                body: ["updatedAt": now.milliseconds]
            )
        }
    }

    /// History writes are best-effort: a failed save must not lose the reply
    /// the user is looking at, so it surfaces as a banner instead of throwing.
    /// Returns whether the write reached the server.
    @discardableResult
    func persist(_ operation: @escaping () async throws -> JSONValue) async -> Bool {
        do {
            _ = try await operation()
            return true
        } catch is CancellationError {
            // The user stopped the reply; history writes still matter.
            return (try? await Task.detached { try await operation() }.value) != nil
        } catch {
            report(error, prefix: "Couldn't save to chat history. ")
            return false
        }
    }

    // MARK: Titles

    func generateTitle(for threadID: String, question: String?, reply: String) async {
        pendingTitleThreads.remove(threadID)
        // Off by default in the web app: the first line of the question is the title.
        guard autoTitle, let question, !question.isEmpty, !reply.isEmpty,
              let thread = threads.first(where: { $0.id == threadID }) else { return }
        let provisional = thread.title

        let excerpt = "User: \(String(question.prefix(600)))\nAssistant: \(String(reply.prefix(600)))"
        guard let request = titleRequest(for: thread, excerpt: excerpt, prompt: Self.titlePrompt),
              let raw = await titleText(payload: request.payload, streamed: request.streamed),
              let title = Self.normalizeTitle(raw),
              let index = threads.firstIndex(where: { $0.id == threadID }),
              // A rename made while the title was being written wins.
              threads[index].title == provisional else { return }

        threads[index].title = title
        // A reply written on this device does not wait for the chat's
        // creation; a chat still not created takes the title with it.
        await waitUntilCreated(threadID)
        guard !unsyncedThreadIDs.contains(threadID) else { return }
        _ = try? await api.send(
            "PATCH", "/api/chat/threads/\(Self.pathComponent(threadID))",
            body: ["title": title, "expectedTitle": provisional]
        )
    }

    /// Runs the title request. Connections answer as an event stream even
    /// when asked not to stream, so cloud titles are read as one.
    func titleText(payload: [String: Any], streamed: Bool) async -> String? {
        guard streamed else {
            let json = try? await api.send("POST", "/v1/chat/completions", body: payload, timeout: 60)
            return json?["choices"][0]["message"]["content"].string
        }
        var request = payload
        request["stream"] = true
        var accumulator = StreamAccumulator()
        do {
            for try await event in completionEvents(request) {
                if event.data == "[DONE]" { break }
                guard let data = event.data.data(using: .utf8),
                      let chunk = try? JSONValue(data: data) else { continue }
                if !chunk["error"].isNull { return nil }
                accumulator.consume(chunk)
            }
        } catch {
            return nil
        }
        let text = accumulator.parts(final: true).compactMap { part -> String? in
            if case .text(let value) = part { return value }
            return nil
        }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    private static let titlePrompt =
        "Write 1 concise chat title summarizing the conversation topic, not the user's exact wording. "
        + "Use the assistant reply as context when provided. Rules: 2-6 words, no quotes, no punctuation, "
        + "do not echo input. Write the title in the same language as the conversation. Output title only."

    /// The web app's title for a chat that is not titled by a model: the
    /// first line of the question, whitespace collapsed, at most 120 UTF-16
    /// units including the ellipsis.
    static func provisionalTitle(from text: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let cleaned = firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !cleaned.isEmpty else { return ChatThread.untitled }
        let limit = 120
        guard cleaned.utf16.count > limit else { return cleaned }
        var clipped = ""
        for character in cleaned {
            if clipped.utf16.count + character.utf16.count > limit - 1 { break }
            clipped.append(character)
        }
        while clipped.last?.isWhitespace == true { clipped.removeLast() }
        return clipped + "…"
    }

    static func normalizeTitle(_ raw: String) -> String? {
        var text = StreamAccumulator.split(content: raw).answer
        text = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        text = text.replacingOccurrences(of: "Title:", with: "", options: [.caseInsensitive, .anchored])
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”‘’`*#.:;-—"))
        let words = text.split(separator: " ").prefix(6).joined(separator: " ")
        let title = String(words.prefix(60)).trimmingCharacters(in: .whitespaces)
        // A small model sometimes answers with the instruction's own words;
        // the first line of the question is a better title than that.
        guard title.count >= 2, !placeholderTitles.contains(title.lowercased()) else { return nil }
        return title
    }

    private static let placeholderTitles: Set<String> = [
        "title", "chat title", "conversation title", "new chat", "untitled", "untitled chat",
    ]

    // MARK: Errors

    /// Shows the error in the banner, or hands it to the app shell when it
    /// means the session is unusable. Returns the message that was shown.
    @discardableResult
    func report(_ error: Error, prefix: String = "") -> String? {
        if error is CancellationError { return nil }
        if let apiError = error as? APIError {
            switch apiError {
            case .cloudflareAccessRequired, .sessionExpired, .passwordChangeRequired:
                onFatalError?(apiError)
                return nil
            default:
                break
            }
        }
        let description = Self.plainFailure((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        banner = prefix + description
        return prefix + description
    }

    /// The server's refusal when no model is loaded, put plainly.
    static func plainFailure(_ message: String) -> String {
        message.hasPrefix("No model loaded") ? "No model is loaded on the server. Load one to continue." : message
    }

    /// What a failed reply says. When no model was loaded (it was unloaded
    /// on another device, say), the status is read again, so the top bar
    /// and the composer show that, and the open chat offers its model to load.
    func replyFailureText(_ message: String) -> String {
        let plain = Self.plainFailure(message)
        guard plain != message else { return message }
        // A load started here reads the status itself once it ends.
        guard loadProgress == nil else { return plain }
        let session = self.session
        Task {
            await refreshStatus()
            // While a model loads (from another device, say), Load is not offered over it.
            guard session == self.session, !hasModel, loadProgress == nil, status?.loading.isEmpty ?? true,
                  let thread = currentThread,
                  !thread.modelID.isEmpty, CloudModel.parseThreadModelID(thread.modelID) == nil else { return }
            modelHint = ChatModelHint(threadID: thread.id, modelID: thread.modelID, variant: thread.modelGgufVariant)
        }
        return plain
    }

    static func pathComponent(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - Stream accumulation

/// Folds OpenAI-style streaming chunks (plus Unsloth tool frames) into
/// reasoning, answer text and tool calls, in the order they happened.
struct StreamAccumulator {
    private enum Segment {
        /// Thinking streamed as `reasoning_content`.
        case reasoning(String)
        case content(String)
        case tool(ToolCall)
        /// Thinking or content that can no longer grow, split and trimmed
        /// once so each update does not split it again.
        case settled(thinking: String, answer: String)
    }

    /// A stretch of thinking, from its first piece to the first answer text
    /// or tool call after it.
    private struct ThinkingSpan {
        /// The segment it began in.
        var segment: Int
        var start: Date
        var end: Date?
        /// How long the server says it took. A model that hands over its
        /// thinking in one piece gives no other way to know.
        var serverSeconds: Double?

        func seconds(until now: Date) -> Double {
            serverSeconds ?? (end ?? now).timeIntervalSince(start)
        }
    }

    private var segments: [Segment] = []
    /// Inline thinking in the last content segment, followed as it grows.
    private var inlineThinking = InlineThinkingScan()
    /// The `reasoning_content` segment more thinking still joins: nothing
    /// shown has come after it yet.
    private var openReasoning: Int?
    private var reasoningSegments = 0
    private var spans: [ThinkingSpan] = []
    private(set) var finishReason: String?
    private(set) var usage: JSONValue = .null
    private var timingSelection = StreamTimings()
    var timings: JSONValue { timingSelection.resolved }
    /// Latest server status line, cleared once text flows again.
    private(set) var activity: String?
    /// The status line reports waiting or prompt progress, which the first
    /// token ends; a tool's status stays until the tool is done.
    private var activityIsProgress = false
    /// The server's decode speed for the pass being written, from its
    /// progress frames; none while the prompt is read or a tool runs.
    private(set) var liveRate: Double?
    /// Older turns the server left out of the model's context, merged over
    /// the reply, and where in the reply each cut happened.
    private(set) var truncation: JSONValue?
    private(set) var compactionMarkers: [JSONValue] = []

    /// The sandbox the reply's tools run in; finished calls record it.
    var sandboxSession: String?
    /// Segments of calls that have not finished, by the server's call id.
    /// Ids restart with each model turn, so a finished call's id can come
    /// back for a new call.
    private var openTools: [String: Int] = [:]
    /// Argument text streamed for calls whose arguments are not final yet.
    private var streamingArguments: [Int: String] = [:]

    /// `now` is when the chunk was produced; a replayed reply passes the
    /// server's time so thinking time is measured as it happened.
    mutating func consume(_ chunk: JSONValue, at now: Date = Date()) {
        if let type = chunk["type"].string, chunk["choices"].isNull {
            consumeControlFrame(type, chunk, at: now)
            return
        }
        // The same frames can also ride inside an ordinary chunk.
        if chunk["_admissionStatus"].object != nil {
            consumeControlFrame("admission_status", chunk["_admissionStatus"], at: now)
            return
        }
        if chunk["_generationProgress"].object != nil {
            consumeControlFrame("generation_progress", chunk["_generationProgress"], at: now)
            return
        }
        if chunk["context_truncated"].object != nil {
            consumeControlFrame("context_truncated", chunk["context_truncated"], at: now)
            return
        }
        // A provider's own tools (web search, code, images) send their calls this way.
        if let type = chunk["_toolEvent"]["type"].string {
            consumeControlFrame(type, chunk["_toolEvent"], at: now)
            return
        }
        if !chunk["usage"].isNull { usage = chunk["usage"] }
        timingSelection.consume(chunk)

        for choice in chunk["choices"].array {
            let delta = choice["delta"]
            if let piece = delta["reasoning_content"].string ?? delta["reasoning"].string, !piece.isEmpty {
                appendReasoning(piece, at: now)
                clearProgress()
            }
            if let piece = delta["content"].string, !piece.isEmpty {
                appendContent(piece, at: now)
                activity = nil
                activityIsProgress = false
            }
            if let reason = choice["finish_reason"].string { finishReason = reason }
        }
    }

    /// Adds streamed thinking to the open thinking segment, or starts one
    /// where the reply is now: after a tool call or answer text, thinking
    /// is a new block.
    private mutating func appendReasoning(_ piece: String, at now: Date) {
        if let index = openReasoning, case .reasoning(var text) = segments[index] {
            // Emptied first, so `text` is the only copy and grows without being copied.
            segments[index] = .reasoning("")
            text += piece
            segments[index] = .reasoning(text)
            return
        }
        // Blank thinking shows nothing, and would only split the answer it lands in.
        if case .content? = segments.last, inlineThinking.hasAnswer, piece.allSatisfy(\.isWhitespace) { return }
        append(.reasoning(piece))
        reasoningSegments += 1
        openReasoning = segments.count - 1
        startThinking(at: now)
    }

    /// Adds streamed text to the last content segment, growing it in place,
    /// or starts a new one after a tool call or thinking.
    private mutating func appendContent(_ piece: String, at now: Date) {
        if case .content(var text)? = segments.last {
            // Emptied first, as above.
            segments[segments.count - 1] = .content("")
            text += piece
            segments[segments.count - 1] = .content(text)
        } else {
            inlineThinking = InlineThinkingScan()
            append(.content(piece))
        }
        inlineThinking.read(piece)
        // Models that inline their thinking as <think>…</think> in `content`.
        if inlineThinking.hasThinking { startThinking(at: now) }
        if inlineThinking.hasAnswer { endThinking(at: now) }
    }

    /// Adds a segment after the last one, which can then no longer grow.
    private mutating func append(_ segment: Segment) {
        if case .content(let text)? = segments.last {
            let shown = Self.shown(content: text)
            segments[segments.count - 1] = .settled(thinking: shown.thinking, answer: shown.answer)
        }
        segments.append(segment)
    }

    /// Thinking began in the last segment, unless it continues a stretch
    /// that is still open or already began there.
    private mutating func startThinking(at now: Date) {
        let segment = segments.count - 1
        if let last = spans.last, last.end == nil || last.segment == segment { return }
        spans.append(ThinkingSpan(segment: segment, start: now))
    }

    /// Answer text or a tool call came after the thinking.
    private mutating func endThinking(at now: Date) {
        if let last = spans.indices.last, spans[last].end == nil { spans[last].end = now }
        if let index = openReasoning, case .reasoning(let text) = segments[index] {
            segments[index] = .settled(thinking: text.trimmingCharacters(in: .whitespacesAndNewlines), answer: "")
        }
        openReasoning = nil
    }

    /// Speed, token counts and thinking time of the reply.
    func stats(durationSeconds: Double?, cancelled: Bool) -> GenerationStats {
        let timings = self.timings
        var stats = GenerationStats()
        stats.tokensPerSecond = GenerationStats.shownRate(timings)
        stats.completionTokens = timings["predicted_n"].int ?? usage["completion_tokens"].int
        stats.promptTokens = timings["prompt_n"].int ?? usage["prompt_tokens"].int
        stats.durationSeconds = durationSeconds
        stats.finishReason = cancelled ? "cancelled" : finishReason
        noteThinking(shown(final: true).thinkingTimes, in: &stats)
        return stats
    }

    /// Puts the reply's thinking time in `stats`, with each block's when
    /// there are several, in whole seconds as the web app saves them. A
    /// single block keeps only the total.
    func noteThinking(_ times: [Double], in stats: inout GenerationStats) {
        stats.reasoningSeconds = reasoningDuration
        stats.reasoningDurations = times.count > 1 ? times.map { max(0, $0.rounded()) } : []
    }

    private mutating func showProgress(_ text: String) {
        activity = text
        activityIsProgress = true
    }

    private mutating func clearProgress() {
        guard activityIsProgress else { return }
        activity = nil
        activityIsProgress = false
    }

    private mutating func consumeControlFrame(_ type: String, _ frame: JSONValue, at now: Date) {
        switch type {
        case "reasoning_summary":
            // Belongs to the thinking that began last, as in the web app.
            if let last = spans.indices.last, spans[last].serverSeconds == nil,
               let milliseconds = frame["duration_ms"].double, milliseconds.isFinite, milliseconds >= 0 {
                spans[last].serverSeconds = milliseconds / 1000
            }
        case "admission_status":
            // The server is busy with other replies and has queued this one.
            if frame["state"].string == "waiting" {
                showProgress(frame["reason"].string == "context_capacity"
                    ? "Waiting for room on the server…"
                    : "Waiting for a free slot on the server…")
            } else {
                clearProgress()
            }
        case "generation_progress":
            switch frame["phase"].string {
            case "prefill":
                let cached = frame["cached"].int ?? 0
                guard let processed = frame["processed"].int, let total = frame["total"].int,
                      total > cached else { break }
                let percent = min(99, max(0, (processed - cached) * 100 / (total - cached)))
                liveRate = nil
                showProgress("Reading the conversation… \(percent)%")
            case "compacting":
                liveRate = nil
                showProgress("Condensing older messages…")
            case "loading":
                liveRate = nil
                showProgress("Loading the model…")
            case "decode":
                if let rate = frame["tok_per_s"].double, rate.isFinite, rate > 0 { liveRate = rate }
                clearProgress()
            case "compaction_failed":
                clearProgress()
            default:
                break
            }
        case "context_truncated":
            var report = frame
            if case .object(var object) = frame {
                object.removeValue(forKey: "type")
                report = .object(object)
            }
            clearProgress()
            if ContextTruncation.wasShortened(report) {
                let last = compactionMarkers.last?["truncation"]
                if last == nil || report["checkpoint_started"].bool == true
                    || ContextTruncation.boundary(report) > ContextTruncation.boundary(last ?? .null) {
                    compactionMarkers.append(.object([
                        "afterToolCallId": lastToolCallID.map(JSONValue.string) ?? .null,
                        "truncation": report,
                    ]))
                }
            }
            truncation = truncation.map { ContextTruncation.merge($0, report) } ?? report
        case "tool_approved":
            // Allowed on this or another device; the call now runs.
            let approvalID = frame["approval_id"].string
            let match = openTools[frame["tool_call_id"].string ?? ""] ?? segments.firstIndex {
                if case .tool(let call) = $0 { return approvalID != nil && call.approvalID == approvalID }
                return false
            }
            guard let index = match, case .tool(var call) = segments[index] else { return }
            call.approvalID = nil
            call.imageDisclosure = nil
            segments[index] = .tool(call)
        case "tool_status":
            let text = frame["content"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            activity = text.isEmpty ? nil : text
            activityIsProgress = false
        case "tool_start":
            let serverID = frame["tool_call_id"].string ?? ""
            // Time spent in tools is not thinking time.
            endThinking(at: now)
            liveRate = nil
            let approvalID = frame["awaiting_confirmation"].bool == true ? frame["approval_id"].string : nil
            let arguments = Self.argumentsText(frame)
            if approvalID != nil {
                activity = nil
                activityIsProgress = false
            }
            if let index = openTools[serverID], case .tool(var call) = segments[index] {
                // A repeated start for a running call (once its arguments are
                // complete, or once it waits for approval) updates it.
                call.approvalID = approvalID
                if !ToolCall.isEmptyArguments(arguments) {
                    call.arguments = arguments
                    streamingArguments[index] = nil
                }
                Self.merge(frame, into: &call)
                segments[index] = .tool(call)
                return
            }
            let taken = serverID.isEmpty || segments.contains {
                if case .tool(let call) = $0 { return call.id == serverID } else { return false }
            }
            var call = ToolCall(
                // The position keeps the id the same when the reply is replayed.
                id: taken ? "\(serverID.isEmpty ? "tool" : serverID):\(segments.count - reasoningSegments)" : serverID,
                name: frame["tool_name"].string ?? "tool",
                arguments: arguments,
                result: nil,
                approvalID: approvalID
            )
            Self.merge(frame, into: &call)
            append(.tool(call))
            if !serverID.isEmpty { openTools[serverID] = segments.count - 1 }
            if ToolCall.isEmptyArguments(arguments) { streamingArguments[segments.count - 1] = "" }
        case "tool_args":
            // The model is still writing the call's arguments (code, a command).
            guard let index = openTools[frame["tool_call_id"].string ?? ""],
                  let streamed = streamingArguments[index],
                  let text = frame["text"].string, !text.isEmpty,
                  case .tool(var call) = segments[index] else { return }
            streamingArguments[index] = streamed + text
            call.arguments = streamed + text
            segments[index] = .tool(call)
        case "tool_output":
            // What a running call prints, as it prints it.
            guard let index = openTools[frame["tool_call_id"].string ?? ""],
                  let text = frame["text"].string, !text.isEmpty,
                  case .tool(var call) = segments[index] else { return }
            call.liveOutput += text
            // Only the latest output is shown while it runs; the result keeps all of it.
            if call.liveOutput.utf8.count > 200_000 { call.liveOutput = String(call.liveOutput.suffix(100_000)) }
            segments[index] = .tool(call)
        case "tool_end":
            let serverID = frame["tool_call_id"].string ?? ""
            let open = openTools[serverID]
            let fallback = segments.indices.last {
                if case .tool(let call) = segments[$0] { return call.result == nil } else { return false }
            }
            // A provider can end its own call again with more: a web search's
            // sources, or a picture Gemini's code drew.
            func ended() -> Int? {
                segments.indices.last {
                    guard case .tool(let call) = segments[$0],
                          call.id == serverID || call.id.hasPrefix(serverID + ":") else { return false }
                    return call.isProviderBuiltin
                }
            }
            guard let index = open ?? (serverID.isEmpty ? fallback : ended()),
                  case .tool(var call) = segments[index] else { return }
            openTools[serverID] = nil
            streamingArguments[index] = nil
            let parsed = ToolEnvelope.parse(
                toolName: call.name, raw: frame["result"].string ?? "", sessionID: sandboxSession ?? "_default"
            )
            call.result = parsed.text
            call.resultObject = parsed.stored.string == nil ? parsed.stored : nil
            if call.name == "image_generation", let image = frame["image_b64"].string, !image.isEmpty {
                // Stored as the web app stores it.
                var stored: [String: JSONValue] = [
                    "image_b64": .string(image),
                    "image_mime": .string(frame["image_mime"].string ?? "image/png"),
                ]
                for key in ["size", "quality", "background", "prompt"] where !frame[key].isNull {
                    stored[key] = frame[key]
                }
                call.result = ""
                call.resultObject = .object(stored)
            }
            call.approvalID = nil
            call.imageDisclosure = nil
            call.liveOutput = ""
            if ToolCall.isEmptyArguments(call.arguments), frame["arguments"].object?.isEmpty == false {
                call.arguments = Self.argumentsText(frame)
            }
            call.addGoogleNativeParts(from: frame["google"])
            Self.merge(frame, into: &call)
            segments[index] = .tool(call)
            activity = nil
            activityIsProgress = false
        case "tool_model_note":
            // Feedback the server added to a finished call's result for the
            // model only; kept with the call so it is sent back next turn.
            guard let serverID = frame["tool_call_id"].string, !serverID.isEmpty,
                  let suffix = frame["suffix"].string, !suffix.isEmpty else { return }
            // The last match: generated ids restart every round.
            let match = segments.indices.last {
                guard case .tool(let call) = segments[$0] else { return false }
                return call.id == serverID || call.id.hasPrefix(serverID + ":")
            }
            guard let index = match, case .tool(var call) = segments[index] else { return }
            var provenance = call.provenance?.object ?? [:]
            let previous = provenance["model_suffix"]?.string ?? ""
            // A note delivered twice (a replay after a reconnect) is kept once.
            guard !previous.hasSuffix(suffix) else { return }
            provenance["model_suffix"] = .string(previous + suffix)
            call.provenance = .object(provenance)
            segments[index] = .tool(call)
        case "skill_load":
            let card = Self.skillLoadCard(frame)
            consumeControlFrame(card.type, card.frame, at: now)
        default:
            break
        }
    }

    /// The server loading a skill the message @mentioned, as the call the
    /// web app shows for it: asked about first in Ask mode, then loaded or
    /// not.
    private static func skillLoadCard(_ frame: JSONValue) -> (type: String, frame: JSONValue) {
        let status = frame["status"].string
        let pending = status == "loading" || status == "awaiting_approval"
        var card: [String: JSONValue] = [
            "tool_name": .string("studio_load_skill"),
            "tool_call_id": frame["load_id"],
            "arguments": .object([
                "name": frame["name"],
                "resource": .string("SKILL.md"),
                "_studio_skill_load": .bool(true),
            ]),
        ]
        if status == "awaiting_approval" {
            card["awaiting_confirmation"] = .bool(true)
            card["approval_id"] = frame["approval_id"]
        }
        if !pending { card["result"] = .string(frame["detail"].string ?? "Skill loading unavailable.") }
        return (pending ? "tool_start" : "tool_end", .object(card))
    }

    private var lastToolCallID: String? {
        for case .tool(let call) in segments.reversed() { return call.id }
        return nil
    }

    var reasoningDuration: Double? {
        guard !spans.isEmpty else { return nil }
        let now = Date()
        return spans.reduce(0) { $0 + $1.seconds(until: now) }
    }

    /// `final` drops approval prompts: once the stream has ended nothing is
    /// waiting for an answer any more.
    func parts(final: Bool = false) -> [MessagePart] {
        shown(final: final).parts
    }

    /// The reply's parts, thinking where it happened, and the thinking time
    /// of each run of reasoning parts in them.
    func shown(final: Bool = false) -> (parts: [MessagePart], thinkingTimes: [Double]) {
        var parts: [MessagePart] = []
        var times: [Double] = []
        // Time of thinking that began after the last part and shows nothing yet.
        var pending = 0.0
        var span = spans.startIndex
        let now = Date()
        func addThinking(_ text: String) {
            guard !text.isEmpty else { return }
            if case .reasoning(let previous)? = parts.last {
                parts[parts.count - 1] = .reasoning(previous + "\n\n" + text)
            } else {
                parts.append(.reasoning(text))
                times.append(pending)
                pending = 0
            }
        }
        func add(_ part: MessagePart) {
            parts.append(part)
            pending = 0
        }
        for (index, segment) in segments.enumerated() {
            while span < spans.endIndex, spans[span].segment <= index {
                let seconds = spans[span].seconds(until: now)
                if case .reasoning? = parts.last { times[times.count - 1] += seconds } else { pending += seconds }
                span += 1
            }
            switch segment {
            case .reasoning(let text):
                addThinking(text.trimmingCharacters(in: .whitespacesAndNewlines))
            case .content(let text):
                let shown = Self.shown(content: text)
                addThinking(shown.thinking)
                if !shown.answer.isEmpty { add(.text(shown.answer)) }
            case .settled(let thinking, let answer):
                addThinking(thinking)
                if !answer.isEmpty { add(.text(answer)) }
            case .tool(var call):
                if final { call.approvalID = nil }
                add(.toolCall(call))
            }
        }
        return (parts, times)
    }

    /// A content segment's thinking and the answer text it shows, if any.
    private static func shown(content: String) -> (thinking: String, answer: String) {
        let split = split(content: content)
        let thinking = split.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        if split.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (thinking, "") }
        return (thinking, split.answer.trimmingCharacters(in: .newlines))
    }

    /// Splits a leading `<think>` block out of `content`. Tolerates a partial
    /// opening tag and a missing closing tag, both normal mid-stream.
    static func split(content: String) -> (reasoning: String, answer: String) {
        let open = "<think>"
        let close = "</think>"
        let trimmed = content.drop(while: { $0.isWhitespace })
        if trimmed.isEmpty { return ("", "") }
        if open.hasPrefix(trimmed) { return ("", "") } // "<thi" so far
        guard trimmed.hasPrefix(open) else {
            // Some templates emit only the closing tag after silent thinking.
            if let range = content.range(of: close), !content[..<range.lowerBound].contains("<") {
                return (String(content[..<range.lowerBound]), String(content[range.upperBound...]))
            }
            return ("", content)
        }
        let body = trimmed.dropFirst(open.count)
        if let range = body.range(of: close) {
            return (String(body[..<range.lowerBound]), String(body[range.upperBound...]))
        }
        // Hide a partially streamed "</thi".
        var thinking = String(body)
        for length in stride(from: close.count - 1, to: 0, by: -1) where thinking.hasSuffix(close.prefix(length)) {
            thinking.removeLast(length)
            break
        }
        return (thinking, "")
    }
}

/// Whether a streaming content segment holds thinking and answer text, as
/// `StreamAccumulator.split(content:)` divides it, worked out from each new
/// piece alone instead of the whole segment.
private struct InlineThinkingScan {
    private enum Stage {
        /// Only whitespace, or the start of "<think>", so far.
        case opening
        /// Inside a leading <think> block.
        case thinkBlock
        /// Content that does not open with <think>; a "</think>" at its
        /// first "<" still ends silent thinking.
        case plain
    }

    private static let open = Array("<think>".unicodeScalars)
    private static let close = Array("</think>".unicodeScalars)

    private(set) var hasThinking = false
    private(set) var hasAnswer = false

    private var stage = Stage.opening
    private var sawLeadingSpace = false
    /// What follows the leading whitespace while it may still be "<think>".
    private var head: [Unicode.Scalar] = []
    /// Characters of "</think>" matched so far; `nil` once it can no longer
    /// end the thinking.
    private var closeMatched: Int? = 0
    private var closed = false
    /// In a <think> block: its text so far is still a start of "</think>".
    private var bodyIsCloseStart = true
    private var bodyCount = 0
    /// Plain content: text came before its first "<".
    private var sawTextBeforeTag = false
    private var plainHasText = false

    mutating func read(_ piece: String) {
        for scalar in piece.unicodeScalars { read(scalar) }
    }

    private mutating func read(_ scalar: Unicode.Scalar) {
        switch stage {
        case .opening:
            if head.isEmpty, scalar.properties.isWhitespace {
                sawLeadingSpace = true
                return
            }
            head.append(scalar)
            if head.count <= Self.open.count, Array(Self.open.prefix(head.count)) == head { return }
            if head.count == Self.open.count + 1, Array(head.prefix(Self.open.count)) == Self.open {
                stage = .thinkBlock
                readThinkBlock(scalar)
                return
            }
            stage = .plain
            if sawLeadingSpace { sawTextBeforeTag = true }
            for scalar in head { readPlain(scalar) }
            head = []
        case .thinkBlock:
            readThinkBlock(scalar)
        case .plain:
            readPlain(scalar)
        }
    }

    /// In a <think> block, the text up to "</think>" is thinking and the
    /// text after it the answer.
    private mutating func readThinkBlock(_ scalar: Unicode.Scalar) {
        if closed {
            if !Self.isBlank(scalar) { hasAnswer = true }
            return
        }
        bodyIsCloseStart = bodyIsCloseStart && bodyCount < Self.close.count && Self.close[bodyCount] == scalar
        bodyCount += 1
        let matched = closeMatched ?? 0
        if Self.close[matched] == scalar {
            closeMatched = matched + 1
        } else {
            closeMatched = scalar == "<" ? 1 : 0
        }
        if closeMatched == Self.close.count {
            closed = true
            hasThinking = bodyCount > Self.close.count
        } else {
            // A partly streamed "</think>" at the end is not shown as thinking.
            hasThinking = !bodyIsCloseStart
        }
    }

    /// Plain content is all answer, unless its first "<" opens "</think>":
    /// then what came before it is thinking.
    private mutating func readPlain(_ scalar: Unicode.Scalar) {
        if closed {
            if !Self.isBlank(scalar) { hasAnswer = true }
            return
        }
        if !Self.isBlank(scalar) { plainHasText = true }
        if let matched = closeMatched {
            if matched == 0 {
                if scalar == "<" { closeMatched = 1 } else { sawTextBeforeTag = true }
            } else if Self.close[matched] == scalar {
                closeMatched = matched + 1
                if matched + 1 == Self.close.count {
                    closed = true
                    hasThinking = sawTextBeforeTag
                    hasAnswer = false
                    return
                }
            } else {
                closeMatched = nil
            }
        }
        hasAnswer = plainHasText
    }

    private static func isBlank(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}

// MARK: - Per-device chat settings

@MainActor
@Observable
final class ChatSettings {
    private enum Keys {
        static let systemPrompt = "chat.systemPrompt"
        static let temperature = "chat.temperature"
        static let maxTokens = "chat.maxTokens"
        static let reasoningEnabled = "chat.reasoningEnabled"
        static let reasoningEffort = "chat.reasoningEffort"
        static let sampling = "chat.sampling"
        static let seed = "chat.seed"
        static let webSearchEnabled = "chat.webSearchEnabled"
        static let appearance = "app.appearance"
    }

    private let defaults = UserDefaults.standard

    var systemPrompt: String { didSet { defaults.set(systemPrompt, forKey: Keys.systemPrompt) } }
    /// `nil` uses the loaded model's recommended value.
    var temperature: Double? { didSet { defaults.set(temperature, forKey: Keys.temperature) } }
    var maxTokens: Int? { didSet { defaults.set(maxTokens, forKey: Keys.maxTokens) } }
    /// Sampling values beyond temperature, by their web names; absent ones
    /// use the model's recommendation.
    var advancedSampling: [String: Double] { didSet { defaults.set(advancedSampling, forKey: Keys.sampling) } }
    /// A fixed seed makes replies repeatable; `nil` draws a fresh one.
    var seed: Int? { didSet { defaults.set(seed, forKey: Keys.seed) } }
    /// `nil` until thinking is switched on or off on this device.
    var reasoningEnabled: Bool? { didSet { defaults.set(reasoningEnabled, forKey: Keys.reasoningEnabled) } }
    var reasoningEffort: String? { didSet { defaults.set(reasoningEffort, forKey: Keys.reasoningEffort) } }
    var webSearchEnabled: Bool { didSet { defaults.set(webSearchEnabled, forKey: Keys.webSearchEnabled) } }
    var appearance: Appearance {
        didSet {
            defaults.set(appearance.rawValue, forKey: Keys.appearance)
            appearance.apply()
        }
    }

    init() {
        systemPrompt = defaults.string(forKey: Keys.systemPrompt) ?? ""
        temperature = defaults.object(forKey: Keys.temperature) as? Double
        maxTokens = defaults.object(forKey: Keys.maxTokens) as? Int
        advancedSampling = defaults.dictionary(forKey: Keys.sampling) as? [String: Double] ?? [:]
        seed = defaults.object(forKey: Keys.seed) as? Int
        reasoningEnabled = defaults.object(forKey: Keys.reasoningEnabled) as? Bool
        reasoningEffort = defaults.string(forKey: Keys.reasoningEffort)
        webSearchEnabled = defaults.bool(forKey: Keys.webSearchEnabled)
        appearance = defaults.string(forKey: Keys.appearance).flatMap(Appearance.init(rawValue:)) ?? .system
    }

    /// This device's choice for one sampling value, if it made one.
    func sampling(_ key: SamplingKey) -> Double? {
        let value = key == .temperature ? temperature : advancedSampling[key.rawValue]
        return value.flatMap { key.bounds.contains($0) ? $0 : nil }
    }
}
