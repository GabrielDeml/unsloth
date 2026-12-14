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
}

/// The server's tools as this device uses them: which are switched on (kept
/// per device, like web search), and what the account offers.
@MainActor
@Observable
final class ChatTools {
    private enum Keys {
        static let code = "chat.codeToolsEnabled"
        static let mcp = "chat.mcpEnabled"
        static let webFetch = "chat.webFetchEnabled"
        static let permission = "chat.toolPermissionMode"
    }

    private let defaults = UserDefaults.standard

    /// Python, the terminal and file edits in the chat's sandbox, or the
    /// provider's own code sandbox on connections that have one.
    var codeEnabled: Bool { didSet { defaults.set(codeEnabled, forKey: Keys.code) } }
    var mcpEnabled: Bool { didSet { defaults.set(mcpEnabled, forKey: Keys.mcp) } }
    /// The provider reads web pages the model asks for (Anthropic only).
    var webFetchEnabled: Bool { didSet { defaults.set(webFetchEnabled, forKey: Keys.webFetch) } }
    var permissionMode: ToolPermissionMode {
        didSet { defaults.set(permissionMode.rawValue, forKey: Keys.permission) }
    }

    /// MCP servers switched on for the account; MCP is offered only with one.
    var enabledMCPServers = 0
    /// Skills the model can read, and with Code on also create.
    var skills: [UsableSkill] = []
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

    init() {
        codeEnabled = defaults.bool(forKey: Keys.code)
        mcpEnabled = defaults.bool(forKey: Keys.mcp)
        webFetchEnabled = defaults.bool(forKey: Keys.webFetch)
        permissionMode = defaults.string(forKey: Keys.permission).flatMap(ToolPermissionMode.init(rawValue:)) ?? .auto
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
    var codeToolNames: CodeToolNames {
        guard let cloudModel else {
            return CodeToolNames.select(codeOn: tools.codeEnabled && canRunCode, runsHostedCode: false, providerHostsCode: false)
        }
        var names = CodeToolNames.select(
            codeOn: tools.codeEnabled, runsHostedCode: runsHostedCode(cloudModel), providerHostsCode: cloudModel.providerHostsCode
        )
        if !cloudModel.supportsStudioTools { names.local = [] }
        return names
    }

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

    /// The Tools button has something to offer.
    var showsToolsMenu: Bool { canSearchWeb || canRunCode || canFetchPages }

    var canUseMCP: Bool { canSearchWeb && tools.enabledMCPServers > 0 }

    /// Skills an @mention reaches; none while the model can't use Studio's
    /// tools, as messages then offer no skill tools.
    var mentionableSkills: [UsableSkill] { canSearchWeb ? tools.skills.filter(\.mentionable) : [] }

    /// How many tools the next message can use.
    var activeToolCount: Int {
        (settings.webSearchEnabled && canSearchWeb ? 1 : 0)
            + (tools.codeEnabled && canRunCode ? 1 : 0)
            + (tools.mcpEnabled && canUseMCP ? 1 : 0)
            + (tools.webFetchEnabled && canFetchPages ? 1 : 0)
            + (canSearchWeb && openChatRetrieval != .off ? 1 : 0)
    }

    /// The sandbox a chat's tools run in: the project's for a project chat,
    /// else the chat's own.
    func sandboxSessionID(for threadID: String) -> String {
        if let project = threads.first(where: { $0.id == threadID })?.projectID, !project.isEmpty {
            return "project-\(project)"
        }
        return threadID
    }

    /// The approval mode for a chat: every call asks when either this device
    /// or the chat itself (as set in the web app) says so.
    func permissionMode(threadID: String) -> ToolPermissionMode {
        let stored = threads.first { $0.id == threadID }?.settings?.values["permissionMode"]?.string
        return stored == ToolPermissionMode.ask.rawValue ? .ask : tools.permissionMode
    }

    /// The tool fields of a chat request, as the web app sends them.
    /// `history` is the conversation sent with it, whose @mentions of a
    /// skill let the model read that skill.
    func toolRequestFields(threadID: String, history: [ChatMessage]) -> [String: Any] {
        let retrieval = canSearchWeb ? retrievalScope(threadID: threadID) : nil
        let codeOn = tools.codeEnabled && canRunCode
        let code = codeToolNames
        var names: [String] = retrieval == nil ? [] : ["search_knowledge_base"]
        if settings.webSearchEnabled, canSearchWeb { names.append("web_search") }
        if canSearchWeb {
            let texts = history.filter { $0.role == .user }.map(\.text)
            names += UsableSkill.toolNames(tools.skills, codeOn: codeOn, userTexts: texts)
        }
        names += code.local
        // Tools the provider runs itself ride along with Studio's.
        let hosted = (tools.webFetchEnabled && canFetchPages ? ["web_fetch"] : []) + code.hosted
        let mcp = tools.mcpEnabled && canUseMCP
        let mode = permissionMode(threadID: threadID)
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
            "max_tool_calls_per_message": mcp ? 9999 : 50,
            "tool_call_timeout": 600,
            "background_tool_calls": true,
            "nudge_tool_calls": cloudModel == nil,
        ]
        // "auto" leaves it out, so the server still runs safe calls without asking.
        if mode == .ask { fields["confirm_tool_calls"] = true }
        if let retrieval { fields["rag_scope"] = retrieval }
        return fields
    }

    // MARK: MCP servers

    /// Counts the MCP servers switched on for the account. Quiet on failure:
    /// a server without MCP support offers none.
    func refreshMCPServers() async {
        let session = self.session
        guard let json = try? await api.send("GET", "/api/mcp/servers/", timeout: 20),
              session == self.session else { return }
        let count = json.array.filter { $0["is_enabled"].bool ?? true }.count
        if count != tools.enabledMCPServers { tools.enabledMCPServers = count }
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
        tools.enabledMCPServers = 0
        tools.skills = []
        tools.knowledgeBases = nil
        tools.deletedKnowledgeBases = []
        tools.retrievalAvailable = true
        tools.newChatRetrieval = .off
        tools.alwaysAllowed = [:]
        tools.waitingApprovals = [:]
        tools.seenApprovals = []
        tools.toolCallsPaused = false
        ToolImageLoader.clear()
    }
}
