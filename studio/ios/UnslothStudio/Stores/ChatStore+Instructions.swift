// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// What the server adds to chats beyond their own settings: the account's
/// global system prompt, Studio's AGENTS.md, a project's instructions and
/// documents, and the skills and knowledge bases the Tools menu offers.
/// Read with the account's chat settings, and again as a reply starts; a
/// failed read keeps what was read before.
extension ChatStore {
    // MARK: Reading

    func refreshAccountExtras() async {
        async let prompt: Void = refreshGlobalPrompt()
        async let agents: Void = refreshAgentsMd(project: nil)
        async let skills: Void = refreshSkills()
        async let bases: Void = refreshKnowledgeBases()
        _ = await (prompt, agents, skills, bases)
    }

    private func refreshGlobalPrompt() async {
        let session = self.session
        guard let json = try? await api.send("GET", "/api/settings/client-preferences", timeout: 20),
              session == self.session else { return }
        let global = json["globalSystemPrompt"]
        settingsWrites.instructions.globalPrompt = global["systemPrompt"].string ?? ""
        settingsWrites.instructions.globalVariables = global["systemVariables"].string ?? ""
    }

    /// Studio's AGENTS.md; for a project, the server adds the project folder's own.
    private func refreshAgentsMd(project: String?) async {
        let session = self.session
        let query = project.map { [URLQueryItem(name: "project_id", value: $0)] } ?? []
        guard let json = try? await api.send("GET", "/api/chat/agents-md", query: query, timeout: 20),
              session == self.session, let text = json["text"].string else { return }
        settingsWrites.instructions.agentsMd[project ?? ""] = text
    }

    /// Reads what a project chat gets from its project.
    private func refreshProject(_ projectID: String) async {
        let session = self.session
        let path = Self.pathComponent(projectID)
        async let agents: Void = refreshAgentsMd(project: projectID)
        async let record = try? api.send("GET", "/api/chat/projects/\(path)", timeout: 20)
        async let documents = try? api.send("GET", "/api/rag/projects/\(path)/documents", timeout: 20)
        let (_, project, sources) = await (agents, record, documents)
        guard session == self.session else { return }
        var context = settingsWrites.instructions.projects[projectID] ?? ProjectContext()
        if let project {
            context.instructions = project["archived"].bool == true ? "" : project["instructions"].string ?? ""
        }
        if let sources {
            context.hasSources = sources["documents"].array.contains { $0["status"].string != "failed" }
        }
        settingsWrites.instructions.projects[projectID] = context
    }

    private func refreshSkills() async {
        let session = self.session
        guard let json = try? await api.send("GET", "/api/skills", timeout: 20), session == self.session else { return }
        let usable = json.array.compactMap(UsableSkill.init(json:))
        if usable != tools.skills { tools.skills = usable }
    }

    /// `checking` is a knowledge base a chat chose, which this read finds
    /// deleted when the list does not have it.
    private func refreshKnowledgeBases(checking chosen: String? = nil) async {
        let session = self.session
        guard let json = try? await api.send("GET", "/api/rag/knowledge-bases", timeout: 20),
              session == self.session else { return }
        let available = json["ragAvailable"].bool ?? true
        let bases = json["knowledgeBases"].array.compactMap(KnowledgeBase.init(json:))
        if available != tools.retrievalAvailable { tools.retrievalAvailable = available }
        if bases != tools.knowledgeBases { tools.knowledgeBases = bases }
        // A server that cannot run retrieval lists none, which says nothing about this one.
        if available, let chosen, !bases.contains(where: { $0.id == chosen }) {
            tools.deletedKnowledgeBases.insert(chosen)
        }
    }

    // MARK: Reading for a reply

    /// How long a finished read serves the replies after it, as the web app
    /// keeps AGENTS.md for each send.
    private static let contextFreshness: TimeInterval = 2
    /// The longest a reply waits for those reads.
    private static let contextWait: Duration = .seconds(3)

    /// Reads again, as the web app does for each send, what a reply in
    /// `threadID` takes from the server: AGENTS.md, a project chat's project
    /// instructions and documents, and the knowledge base list when the
    /// chat's choice is not in it. Waits a few seconds at most: a read that
    /// fails or is slow leaves the reply with what was read before, and one
    /// still out then is kept for the replies after it.
    func refreshReplyContext(threadID: String, endedBy stopped: @escaping @MainActor () -> Bool) async {
        var reads: [Task<Void, Never>] = []
        if let project = projectID(ofThread: threadID) {
            // The project's AGENTS.md read includes Studio's own.
            reads.append(projectRead(project))
        } else {
            reads.append(contextRead("agents-md") { await $0.refreshAgentsMd(project: nil) })
        }
        if let base = unlistedKnowledgeBase(ofThread: threadID) { reads.append(knowledgeBaseRead(base)) }
        await ContextWait.wait(for: reads, upTo: Self.contextWait, endedBy: stopped)
    }

    /// Reads what a project chat gets from its project, unless a read is
    /// out or has just ended.
    @discardableResult
    func projectRead(_ projectID: String) -> Task<Void, Never> {
        contextRead("project:\(projectID)") { await $0.refreshProject(projectID) }
    }

    /// Reads the knowledge base list for a chat whose choice is not in it.
    @discardableResult
    func knowledgeBaseRead(_ chosen: String) -> Task<Void, Never> {
        contextRead("knowledge-bases:\(chosen)") { await $0.refreshKnowledgeBases(checking: chosen) }
    }

    /// The read under `key` that is out or ended moments ago, else a new one.
    private func contextRead(_ key: String, _ read: @escaping @MainActor (ChatStore) async -> Void) -> Task<Void, Never> {
        if let last = settingsWrites.contextReads[key],
           last.finished.map({ Date().timeIntervalSince($0) < Self.contextFreshness }) ?? true {
            return last.task
        }
        let id = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await read(self)
            // A sign-out meanwhile dropped the record, which stays dropped.
            if settingsWrites.contextReads[key]?.id == id { settingsWrites.contextReads[key]?.finished = Date() }
        }
        settingsWrites.contextReads[key] = ChatSettingsWrites.ContextRead(id: id, task: task)
        return task
    }

    // MARK: Composing

    /// The project a chat belongs to, if any.
    func projectID(ofThread threadID: String) -> String? {
        guard let project = threads.first(where: { $0.id == threadID })?.projectID, !project.isEmpty else { return nil }
        return project
    }

    /// The whole system message for a reply: AGENTS.md, the project's
    /// instructions, the global prompt and the chat's own prompt, with the
    /// global and the chat's prompt filled in at the same instant.
    func composedInstructions(chatPrompt: String, threadID: String, clock: () -> Date) -> String {
        let instructions = settingsWrites.instructions
        let project = projectID(ofThread: threadID)
        // A project's AGENTS.md read includes Studio's own; until it arrives, Studio's alone.
        let agentsMd = project.flatMap { instructions.agentsMd[$0] } ?? instructions.agentsMd[""] ?? ""
        var global = instructions.globalPrompt
        if global.contains("{{") {
            global = SystemPromptTemplate.resolve(global, variables: instructions.globalVariables, at: clock())
        }
        return ChatInstructions.compose(
            agentsMd: agentsMd,
            projectInstructions: project.flatMap { instructions.projects[$0]?.instructions } ?? "",
            globalPrompt: global,
            systemPrompt: chatPrompt
        )
    }
}

/// Waits for reads, for a time limit, or until `stopped` says so, whichever
/// comes first, without cancelling the reads.
private final class ContextWait: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    static func wait(
        for reads: [Task<Void, Never>], upTo limit: Duration, endedBy stopped: @escaping @MainActor () -> Bool
    ) async {
        guard !reads.isEmpty else { return }
        let gate = ContextWait()
        var watchers: [Task<Void, Never>] = []
        await withCheckedContinuation { continuation in
            gate.lock.withLock { gate.continuation = continuation }
            watchers.append(Task {
                for read in reads { await read.value }
                gate.open()
            })
            watchers.append(Task {
                try? await Task.sleep(for: limit)
                gate.open()
            })
            watchers.append(Task { @MainActor in
                while !Task.isCancelled, !stopped() {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                gate.open()
            })
        }
        watchers.forEach { $0.cancel() }
    }

    private func open() {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
}
