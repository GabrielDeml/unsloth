// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import Observation

/// How tool calls are approved, as the web app's permission levels. Full
/// access and the no-prompt level are left to the web app.
enum ToolPermissionMode: String, CaseIterable, Identifiable {
    /// Every call waits for Allow or Deny.
    case ask
    /// Only calls that look risky wait; the rest run.
    case auto

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: return "Ask for approval"
        case .auto: return "Approve for me"
        }
    }

    /// A mode as the web app saves it. Its "Run automatically" is not
    /// offered here, so the phone approves for the user instead. A mode this
    /// app does not know asks, as the server treats it.
    init(webMode: String) {
        self = webMode == "auto" || webMode == "off" ? .auto : .ask
    }

    /// The account's mode as the web app saves it (`permissionMode`, or the
    /// older `confirmToolCalls`).
    init(accountSettings settings: JSONValue) {
        if let mode = settings["permissionMode"].string {
            self.init(webMode: mode)
        } else {
            self = settings["confirmToolCalls"].bool == true ? .ask : .auto
        }
    }
}

/// The Tools menu's switches a chat can keep for itself, under the web app's
/// names for them in a chat's settings.
enum ToolSwitch: String {
    case webSearch = "toolsEnabled"
    case code = "codeToolsEnabled"
    case images = "imageToolsEnabled"
    case webFetch = "webFetchToolsEnabled"
    case mcp = "mcpEnabledForChat"
    case deepResearch = "deepResearchEnabled"
}

/// The server's tools as this device uses them: which are switched on here
/// (for new chats and chats that keep no choice of their own, like web
/// search), and what the account offers.
@MainActor
@Observable
final class ChatTools {
    private enum Keys {
        static let code = "chat.codeToolsEnabled"
        static let mcp = "chat.mcpEnabled"
        static let webFetch = "chat.webFetchEnabled"
        static let images = "chat.imageToolsEnabled"
        static let permission = "chat.toolPermissionMode"
        static let skills = "chat.skillsOn"
        static let computerUse = "chat.computerUseEnabled"
    }

    private let defaults = UserDefaults.standard

    /// Python, the terminal and file edits in the chat's sandbox, or the
    /// provider's own code sandbox on connections that have one.
    var codeEnabled: Bool { didSet { defaults.set(codeEnabled, forKey: Keys.code) } }
    var mcpEnabled: Bool { didSet { defaults.set(mcpEnabled, forKey: Keys.mcp) } }
    /// The provider reads web pages the model asks for (Anthropic only).
    var webFetchEnabled: Bool { didSet { defaults.set(webFetchEnabled, forKey: Keys.webFetch) } }
    /// The model makes pictures: the provider's own image generation, or
    /// the image or video model loaded in Studio.
    var imagesEnabled: Bool { didSet { defaults.set(imagesEnabled, forKey: Keys.images) } }
    /// The approval mode picked on this device, else the account's.
    var permissionMode: ToolPermissionMode {
        get { chosenPermissionMode ?? accountPermissionMode }
        set { chosenPermissionMode = newValue }
    }
    private var chosenPermissionMode: ToolPermissionMode? {
        didSet { defaults.set(chosenPermissionMode?.rawValue, forKey: Keys.permission) }
    }
    /// Every call asks until the account's mode has been read.
    var accountPermissionMode = ToolPermissionMode.ask

    /// New chats here follow the account's mode again.
    func followAccountPermissionMode() {
        chosenPermissionMode = nil
    }

    /// The account's MCP servers; `nil` until read, and on a server without MCP.
    var mcpServers: [MCPServer]?
    /// MCP servers switched on for the account; MCP is offered only with one.
    var enabledMCPServers: Int { mcpServers?.filter(\.isEnabled).count ?? 0 }
    /// The server's usable skills, switched on or off for the account.
    var skills: [UsableSkill] = []
    /// The web app's Skills switch, kept on this device as the web app keeps
    /// it in the browser; `nil` follows whether any skill is switched on.
    var skillsSwitch: Bool? { didSet { defaults.set(skillsSwitch, forKey: Keys.skills) } }
    var skillsOn: Bool { skillsSwitch ?? skills.contains(where: \.enabled) }
    /// Skills the model can read, and with Code on also create.
    var offeredSkills: [UsableSkill] { skillsOn ? skills.filter(\.enabled) : [] }
    /// The account's knowledge bases; `nil` until read.
    var knowledgeBases: [KnowledgeBase]?
    /// Knowledge bases chats chose that a later read found deleted.
    var deletedKnowledgeBases = Set<String>()
    /// False when the server cannot run retrieval (no embedding model, say).
    var retrievalAvailable = true
    /// Retrieval for chats started here; each stores it once created.
    var newChatRetrieval = RetrievalChoice.off
    /// Tools the user chose to always allow, by chat, until the app quits.
    var alwaysAllowed: [String: Set<String>] = [:]
    /// Approvals the server is holding, by the reply they belong to.
    var waitingApprovals: [String: Set<String>] = [:]
    /// Approvals already seen, so each is announced at most once.
    @ObservationIgnored var seenApprovals = Set<String>()
    /// The server holds every tool call back (Global HTTPS without "Allow tool calls").
    var toolCallsPaused = false
    /// An image model this account can draw with is loaded in Studio (or
    /// can swap in for the chat model), and a video model is loaded.
    var localImageModelReady = false
    var localVideoModelReady = false
    /// The web app's Computer use switch, kept on this device as the web app
    /// keeps it in the browser. Off for every new install and server.
    var computerUseEnabled: Bool { didSet { defaults.set(computerUseEnabled, forKey: Keys.computerUse) } }
    /// Studio can use the computer it runs on, and is switched on in its
    /// settings (`GET /api/computer-use/status`).
    var computerUseAvailable = false
    var computerUseReady = false

    init() {
        codeEnabled = defaults.bool(forKey: Keys.code)
        mcpEnabled = defaults.bool(forKey: Keys.mcp)
        webFetchEnabled = defaults.bool(forKey: Keys.webFetch)
        imagesEnabled = defaults.bool(forKey: Keys.images)
        chosenPermissionMode = defaults.string(forKey: Keys.permission).flatMap(ToolPermissionMode.init(rawValue:))
        skillsSwitch = defaults.object(forKey: Keys.skills) as? Bool
        // Only a saved true reads as on.
        computerUseEnabled = defaults.object(forKey: Keys.computerUse) as? Bool == true
    }
}

extension ChatStore {
    // MARK: What the model can use

    /// Whether the Code toggle can do anything with the selected model: run
    /// the provider's own code sandbox, or Studio's python and terminal.
    var canRunCode: Bool {
        guard let cloudModel else { return status?.supportsTools ?? false }
        let names = CodeToolNames.select(
            codeOn: true, runsHostedCode: runsHostedCode(cloudModel), providerHostsCode: cloudModel.providerHostsCode
        )
        return !names.hosted.isEmpty || (!names.local.isEmpty && cloudModel.supportsStudioTools)
    }

    /// The code tools the next message sends. Providers with their own
    /// sandbox (OpenAI, Anthropic, Gemini) run code there, never on the
    /// computer Studio is installed on, as in the web app.
    func codeToolNames(threadID: String?) -> CodeToolNames {
        let codeOn = isToolOn(.code, threadID: threadID)
        guard let cloudModel else {
            return CodeToolNames.select(codeOn: codeOn && canRunCode, runsHostedCode: false, providerHostsCode: false)
        }
        var names = CodeToolNames.select(
            codeOn: codeOn, runsHostedCode: runsHostedCode(cloudModel), providerHostsCode: cloudModel.providerHostsCode
        )
        if !cloudModel.supportsStudioTools { names.local = [] }
        return names
    }

    /// The code tools the open chat's next message sends.
    var codeToolNames: CodeToolNames { codeToolNames(threadID: currentThreadID) }

    /// Asked only once this session has read the connection: a model
    /// restored from the last launch does not know whether its connection
    /// now points at a proxy, which must not be sent the provider's tools.
    private func runsHostedCode(_ model: CloudModel) -> Bool {
        model.runsHostedCode && connections.contains { $0.id == model.providerID }
    }

    /// Python runs in the chat's Studio sandbox, so attached files are copied there.
    var pythonRunsInStudio: Bool { codeToolNames.local.contains("python") }

    /// The provider can read web pages for the selected model.
    var canFetchPages: Bool { cloudModel?.fetchesPages ?? false }

    /// The provider makes pictures for the selected model. Asked only once
    /// the connection was read, as for hosted code.
    var makesImagesHosted: Bool {
        guard let cloudModel, cloudModel.makesImages else { return false }
        return connections.contains { $0.id == cloudModel.providerID }
    }

    /// Pictures come from the image or video model loaded in Studio, through
    /// its generate_image / generate_video tools (`localImageTool`). A
    /// provider's own image generation wins.
    var makesImagesLocally: Bool {
        !makesImagesHosted && canSearchWeb && (tools.localImageModelReady || tools.localVideoModelReady)
    }

    /// The Images toggle is shown (the web app's Images pill).
    var canMakeImages: Bool { makesImagesHosted || makesImagesLocally }

    /// The Tools button has something to offer.
    var showsToolsMenu: Bool { canSearchWeb || canRunCode || canFetchPages || canMakeImages }

    var canUseMCP: Bool { canSearchWeb && tools.enabledMCPServers > 0 }

    /// Skills an @mention reaches; none while the model can't use Studio's
    /// tools, as messages then offer no skill tools.
    var mentionableSkills: [UsableSkill] { canSearchWeb ? tools.offeredSkills.filter(\.mentionable) : [] }

    /// How many tools the next message can use.
    var activeToolCount: Int {
        (isToolOnHere(.webSearch) && canSearchWeb ? 1 : 0)
            + (isToolOnHere(.code) && canRunCode ? 1 : 0)
            + (isToolOnHere(.mcp) && canUseMCP ? 1 : 0)
            + (isToolOnHere(.webFetch) && canFetchPages ? 1 : 0)
            + (isToolOnHere(.images) && canMakeImages ? 1 : 0)
            + (canSearchWeb && openChatRetrieval != .off ? 1 : 0)
            + (sendsComputerUse && computerUseProblem == nil ? 1 : 0)
    }

    /// Whether a tool is switched on for a chat's requests and its Tools
    /// menu, as the web app picks it: the chat's own choice when it has one,
    /// else this device's. Whether the model and server can use the tool
    /// now is checked apart, so a chat's "on" never sends a tool that is not
    /// available.
    func isToolOn(_ tool: ToolSwitch, threadID: String?) -> Bool {
        let thread = threadID.flatMap { id in threads.first { $0.id == id } }
        if let own = thread?.settings?.tool(tool) { return own }
        switch tool {
        case .webSearch: return settings.webSearchEnabled
        case .code: return tools.codeEnabled
        case .images: return tools.imagesEnabled
        case .webFetch: return tools.webFetchEnabled
        case .mcp: return tools.mcpEnabled
        case .deepResearch: return research.armed
        }
    }

    func isToolOnHere(_ tool: ToolSwitch) -> Bool { isToolOn(tool, threadID: currentThreadID) }

    /// Saved with the open chat, as the web app does, so the web app shows it
    /// too; with no chat open it is this device's choice, for new chats and
    /// chats that have none of their own. As in the web app, turning Deep
    /// research on turns the other tools off, and turning web search, code,
    /// images or MCP on turns Deep research off; turning one off restores
    /// nothing.
    func setTool(_ tool: ToolSwitch, on: Bool) {
        var changes = [tool: on]
        if on, tool == .deepResearch {
            for other: ToolSwitch in [.webSearch, .code, .images, .webFetch, .mcp] { changes[other] = false }
        } else if on, tool != .webFetch {
            changes[.deepResearch] = false
        }
        // Kimi searches with thinking off: search on turns thinking off, and off turns it back on.
        let kimiThinking = tool == .webSearch && searchExcludesThinking ? !on : nil
        let stopsThinking = kimiThinking == false && reasoningControls?.showsToggle == true && thinkingEnabled
        if let thread = currentThread {
            guard on != isToolOn(tool, threadID: thread.id) else { return }
            var fields = Dictionary(uniqueKeysWithValues: changes.map { ($0.key.rawValue, JSONValue.bool($0.value)) })
            if let kimiThinking { fields["reasoningEnabled"] = .bool(kimiThinking) }
            updateSettings(fields, ofThread: thread.id)
            if stopsThinking { showSearchThinkingNotice(Self.searchStopsThinkingNotice) }
            return
        }
        if let kimiThinking { settings.reasoningEnabled = kimiThinking }
        if stopsThinking { showSearchThinkingNotice(Self.searchStopsThinkingNotice) }
        for (tool, on) in changes {
            switch tool {
            case .webSearch: settings.webSearchEnabled = on
            case .code: tools.codeEnabled = on
            case .images: tools.imagesEnabled = on
            case .webFetch: tools.webFetchEnabled = on
            case .mcp: tools.mcpEnabled = on
            case .deepResearch: research.armed = on
            }
        }
    }

    /// The sandbox a chat's tools run in: the project's for a project chat,
    /// else the chat's own.
    func sandboxSessionID(for threadID: String) -> String {
        if let project = threads.first(where: { $0.id == threadID })?.projectID, !project.isEmpty {
            return "project-\(project)"
        }
        return threadID
    }

    /// The approval mode a chat's requests are sent with and the Approvals
    /// row shows, as the web app picks it: the chat's own mode when it has
    /// one, else the mode picked on this device, else the account's.
    func permissionMode(threadID: String?) -> ToolPermissionMode {
        let thread = threadID.flatMap { id in threads.first { $0.id == id } }
        return thread?.settings?.permissionMode ?? tools.permissionMode
    }

    var openChatPermissionMode: ToolPermissionMode { permissionMode(threadID: currentThreadID) }

    /// Saved with the open chat, as the web app does, so the web app shows it
    /// too; with no chat open it is this device's mode for new chats and for
    /// chats that have none of their own.
    func setPermissionMode(_ mode: ToolPermissionMode) {
        if let thread = currentThread {
            // Picking what the chat already runs with keeps a web app
            // "Run automatically" as it is.
            guard mode != openChatPermissionMode else { return }
            updateSettings(["permissionMode": .string(mode.rawValue)], ofThread: thread.id)
        } else {
            tools.permissionMode = mode
        }
    }

    /// The tool fields of a chat request, as the web app sends them.
    /// `history` is the conversation sent with it, whose @mentions of a
    /// skill let the model read that skill.
    func toolRequestFields(threadID: String, history: [ChatMessage]) -> [String: Any] {
        let retrieval = canSearchWeb ? retrievalScope(threadID: threadID) : nil
        let codeOn = isToolOn(.code, threadID: threadID) && canRunCode
        let code = codeToolNames(threadID: threadID)
        var names: [String] = retrieval == nil ? [] : ["search_knowledge_base"]
        if isToolOn(.webSearch, threadID: threadID), canSearchWeb { names.append("web_search") }
        if canSearchWeb {
            let texts = history.filter { $0.role == .user }.map(\.text)
            names += UsableSkill.toolNames(tools.offeredSkills, codeOn: codeOn, userTexts: texts)
        }
        names += code.local
        let computer = sendsComputerUse
        if computer { names.append("computer") }
        let images = isToolOn(.images, threadID: threadID) && canMakeImages
        if images, makesImagesLocally {
            if tools.localImageModelReady { names.append("generate_image") }
            if tools.localVideoModelReady { names.append("generate_video") }
        }
        // Tools the provider runs itself ride along with Studio's.
        let hosted = (isToolOn(.webFetch, threadID: threadID) && canFetchPages ? ["web_fetch"] : []) + code.hosted
            + (images && makesImagesHosted ? ["image_generation"] : [])
        let mcp = isToolOn(.mcp, threadID: threadID) && canUseMCP
        let mode = permissionMode(threadID: threadID)
        let account = accountChatDefaults
        guard !names.isEmpty || mcp else {
            // Only the provider's tools: the request goes to the provider as is.
            if !hosted.isEmpty { return ["enable_tools": true, "enabled_tools": hosted] }
            guard cloudModel == nil else { return ["enable_tools": false] }
            // A server started with tools forced on runs them anyway, so it
            // is still told which to offer (none) and when to ask.
            var off: [String: Any] = [
                "enable_tools": false,
                "enabled_tools": [String](),
                "permission_mode": mode.rawValue,
                "sandbox_level": "high",
                "bypass_permissions": false,
            ]
            if mode == .ask { off["confirm_tool_calls"] = true }
            return off
        }
        var fields: [String: Any] = [
            "enable_tools": true,
            "enabled_tools": names + hosted,
            "mcp_enabled": mcp,
            "permission_mode": mode.rawValue,
            "sandbox_level": "high",
            "bypass_permissions": false,
            "session_id": sandboxSessionID(for: threadID),
            // MCP chains run long, so the web app lifts the cap while MCP is on.
            "max_tool_calls_per_message": mcp ? 9999 : account.maxToolCalls ?? 50,
            "tool_call_timeout": account.toolCallTimeout.map { $0 >= 9999 ? 9999 : $0 * 60 } ?? 600,
            "background_tool_calls": true,
            // A computer-use step announced and not taken ends the task, so
            // the web app nudges for it with a provider's model too.
            "nudge_tool_calls": (cloudModel == nil || computer) && account.nudgeToolCalls != false,
        ]
        if let heal = account.autoHealToolCalls { fields["auto_heal_tool_calls"] = heal }
        if let dedupe = account.deduplicateToolCalls { fields["deduplicate_tool_calls"] = dedupe }
        // "auto" leaves it out, so the server still runs safe calls without asking.
        if mode == .ask { fields["confirm_tool_calls"] = true }
        if let retrieval { fields["rag_scope"] = retrieval }
        return fields
    }

    // MARK: MCP servers

    /// Reads the account's MCP servers. Quiet on failure: a server without
    /// MCP support offers none.
    func refreshMCPServers() async {
        let session = self.session
        guard let json = try? await api.send("GET", "/api/mcp/servers/", timeout: 20),
              session == self.session else { return }
        let servers = json.array.compactMap(MCPServer.init(json:))
        if servers != tools.mcpServers { tools.mcpServers = servers }
    }

    // MARK: Image and video models

    /// Reads whether the image or video model loaded in Studio can draw for
    /// this account (`localMediaReadyFromStatus`). Quiet on failure: a
    /// server without them offers neither.
    func refreshMediaModels() async {
        let session = self.session
        async let imageStatus = try? api.send("GET", "/api/inference/images/status", timeout: 20)
        async let videoStatus = try? api.send("GET", "/api/inference/video/status", timeout: 20)
        let (image, video) = await (imageStatus, videoStatus)
        guard session == self.session else { return }
        var imageReady = false
        if let image, image["yours"].bool != false {
            if image["loaded"].bool == true {
                // An edit-only model cannot draw from a prompt.
                imageReady = image["workflows"].isNull || image["workflows"].stringArray.contains("txt2img")
            } else {
                imageReady = image["chat_swap_available"].bool == true
            }
        }
        // Ref2VA needs reference media the chat tool never sends.
        let videoReady = video.map {
            $0["loaded"].bool == true && $0["yours"].bool != false && $0["h3_task"].string != "ref2va"
        } ?? false
        if tools.localImageModelReady != imageReady { tools.localImageModelReady = imageReady }
        if tools.localVideoModelReady != videoReady { tools.localVideoModelReady = videoReady }
    }

    // MARK: Approvals

    /// Answers approvals for tools the user chose to always allow in this
    /// chat. A call that would share the user's image, or use the computer,
    /// always asks.
    func allowRemembered(in message: ChatMessage) {
        guard let allowed = tools.alwaysAllowed[message.threadID], !allowed.isEmpty else { return }
        for case .toolCall(let call) in message.parts {
            guard let approvalID = call.approvalID, call.result == nil, call.imageDisclosure == nil,
                  call.name != "computer",
                  allowed.contains(call.name), !decidedApprovals.contains(approvalID) else { continue }
            decide(call, allow: true)
        }
    }

    /// Forgets the account's tool state on sign-out or a server change.
    func resetTools() {
        tools.mcpServers = nil
        tools.skills = []
        tools.knowledgeBases = nil
        tools.deletedKnowledgeBases = []
        tools.retrievalAvailable = true
        tools.newChatRetrieval = .off
        tools.alwaysAllowed = [:]
        tools.waitingApprovals = [:]
        tools.seenApprovals = []
        tools.toolCallsPaused = false
        tools.localImageModelReady = false
        tools.localVideoModelReady = false
        tools.computerUseEnabled = false
        tools.computerUseAvailable = false
        tools.computerUseReady = false
        tools.accountPermissionMode = .ask
        ToolImageLoader.clear()
    }
}
