// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// What the server adds to chats beyond their own settings: the account's
/// global system prompt, Studio's AGENTS.md, a project's instructions and
/// documents, and the skills and knowledge bases the Tools menu offers.
/// Read with the account's chat settings and kept until the next read; a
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
    func refreshProject(_ projectID: String) async {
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

    private func refreshKnowledgeBases() async {
        let session = self.session
        guard let json = try? await api.send("GET", "/api/rag/knowledge-bases", timeout: 20),
              session == self.session else { return }
        let available = json["ragAvailable"].bool ?? true
        let bases = json["knowledgeBases"].array.compactMap(KnowledgeBase.init(json:))
        if available != tools.retrievalAvailable { tools.retrievalAvailable = available }
        if bases != tools.knowledgeBases { tools.knowledgeBases = bases }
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
