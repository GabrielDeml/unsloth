// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

// MARK: - Instructions ahead of a chat's system prompt

/// What the server puts ahead of every chat's own system prompt, as the web
/// app sends it: Studio's AGENTS.md, the project's instructions for a
/// project chat, and the account's global system prompt.
struct ChatInstructions: Equatable {
    /// The account's global system prompt, before its `{{variables}}` are
    /// filled in.
    var globalPrompt = ""
    var globalVariables = ""
    /// AGENTS.md text by project id; "" is the one for chats outside a project.
    var agentsMd: [String: String] = [:]
    /// What a project adds to its chats, by project id.
    var projects: [String: ProjectContext] = [:]

    /// The parts in the web app's order, each skipped when empty. The chat's
    /// own prompt goes last so it has the last word.
    static func compose(agentsMd: String, projectInstructions: String, globalPrompt: String, systemPrompt: String) -> String {
        let agents = agentsMd.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = projectInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            agents.isEmpty ? "" : "<agents_md>\n\(agents)\n</agents_md>",
            project.isEmpty ? "" : "<project_instructions>\n\(project)\n</project_instructions>",
            globalPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
            systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }
}

/// A project's share of its chats' requests.
struct ProjectContext: Equatable {
    /// Empty for an archived project, as the web app sends it.
    var instructions = ""
    /// The project has documents to search, so its chats retrieve from them.
    var hasSources = false
}

// MARK: - Retrieval

/// Where a chat retrieves from (`ragEnabled` and `ragSource` in its settings).
enum RetrievalChoice: Hashable {
    case off
    /// Documents added to the chat itself.
    case thread
    /// A knowledge base, by id.
    case knowledgeBase(String)

    /// From a chat's stored settings, with the account's source where the
    /// chat stored none.
    init(enabled: Bool?, source: JSONValue?, fallback: JSONValue?) {
        guard enabled == true else {
            self = .off
            return
        }
        self = Self.source(source) ?? Self.source(fallback) ?? .thread
    }

    private static func source(_ json: JSONValue?) -> RetrievalChoice? {
        guard let json else { return nil }
        switch json["type"].string {
        case "thread": return .thread
        case "kb": return json["kbId"].string.flatMap { $0.isEmpty ? nil : .knowledgeBase($0) }
        default: return nil
        }
    }

    /// The chat settings that store this choice. Off keeps the source, as
    /// the web app does.
    var settingsChanges: [String: JSONValue] {
        switch self {
        case .off:
            return ["ragEnabled": .bool(false)]
        case .thread:
            return ["ragEnabled": .bool(true), "ragSource": .object(["type": .string("thread")])]
        case .knowledgeBase(let id):
            return ["ragEnabled": .bool(true), "ragSource": .object(["type": .string("kb"), "kbId": .string(id)])]
        }
    }
}

/// A knowledge base on the server (`GET /api/rag/knowledge-bases`).
struct KnowledgeBase: Identifiable, Hashable {
    let id: String
    let name: String

    init?(json: JSONValue) {
        guard let id = json["id"].string, !id.isEmpty else { return nil }
        self.id = id
        name = json["name"].string ?? id
    }
}

/// How retrieval runs, from the chat's settings, then the account's, then
/// the web app's defaults.
struct RetrievalTuning: Equatable {
    var mode = "hybrid"
    var topK = 5
    var autoInject = "auto"
    var autoInjectMinScore = 0.7

    /// Layers `settings` (a chat's or the account's) over these values.
    func merging(_ settings: [String: JSONValue]?) -> RetrievalTuning {
        guard let settings else { return self }
        var tuning = self
        if let mode = settings["ragMode"]?.string, ["hybrid", "lexical", "dense"].contains(mode) { tuning.mode = mode }
        if let topK = settings["ragTopK"]?.int, (1...50).contains(topK) { tuning.topK = topK }
        if let inject = settings["ragAutoInject"]?.string, ["auto", "on", "off"].contains(inject) { tuning.autoInject = inject }
        if let score = settings["ragAutoInjectMinScore"]?.double, (0...1).contains(score) { tuning.autoInjectMinScore = score }
        return tuning
    }

    /// Whether retrieved passages go into the prompt up front. "auto" does
    /// so for models of up to 9B parameters, and for models whose size the
    /// name does not give.
    func injects(model: String) -> Bool {
        switch autoInject {
        case "on": return true
        case "off": return false
        default:
            guard let size = Self.parameterCount(model) else { return true }
            return size <= 9
        }
    }

    /// Billions of parameters from a model name: "Qwen3-30B-A3B" reads as
    /// 30, skipping version digits and active-parameter counts.
    static func parameterCount(_ model: String) -> Double? {
        let name = model.split(separator: "/").last.map(String.init) ?? model
        guard let pattern = try? NSRegularExpression(pattern: #"(?:^|[-_])(\d+(?:\.\d+)?)[Bb](?:[-_]|$)"#),
              let match = pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let range = Range(match.range(at: 1), in: name) else { return nil }
        return Double(name[range])
    }
}

// MARK: - Skills

/// A skill the server can hand the model when it is switched on: valid and
/// not shadowed by another of the same name.
struct UsableSkill: Equatable {
    let name: String
    let description: String
    /// False for skills only the model may pick, which an @mention does not reach.
    let mentionable: Bool
    /// Switched on for the account, as in the web app's Skills menu.
    var enabled: Bool

    init?(json: JSONValue) {
        guard let name = json["name"].string, json["valid"].bool == true,
              json["shadowed"].bool != true else { return nil }
        self.name = name
        description = json["description"].string ?? ""
        mentionable = json["user_invocable"].bool != false
        enabled = json["enabled"].bool == true
    }

    /// What follows the "@" up to `caret` when the word there starts with
    /// one, as the web app finds the mention being typed.
    static func mentionQuery(in text: String, at caret: String.Index) -> Substring? {
        let before = text[..<caret]
        let start = before.lastIndex(where: \.isWhitespace).map(text.index(after:)) ?? text.startIndex
        let word = text[start..<caret]
        guard word.first == "@" else { return nil }
        let query = word.dropFirst()
        guard query.allSatisfy(isMentionCharacter) else { return nil }
        return query
    }

    /// Where the mention holding `query` ends: its name may run on past the
    /// caret, and picking a skill replaces all of it, as in the web app.
    static func mentionEnd(in text: String, after query: Substring) -> String.Index {
        text[query.endIndex...].firstIndex { !isMentionCharacter($0) } ?? text.endIndex
    }

    private static func isMentionCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "-")
    }

    /// The skills offered for a mention being typed, ranked as the web app
    /// ranks them: names that start with `query`, then names that contain
    /// it, then descriptions that do, each in the server's order.
    static func suggestions(_ skills: [UsableSkill], query: Substring) -> [UsableSkill] {
        let needle = query.lowercased()
        var tiers: [[UsableSkill]] = [[], [], []]
        for skill in skills {
            let name = skill.name.lowercased()
            if name.hasPrefix(needle) {
                tiers[0].append(skill)
            } else if name.contains(needle) {
                tiers[1].append(skill)
            } else if skill.description.lowercased().contains(needle) {
                tiers[2].append(skill)
            }
        }
        return Array(tiers.joined().prefix(50))
    }

    /// The skill tools a request offers: reading and creating skills with
    /// Code on, else reading only when a message @mentions a skill.
    static func toolNames(_ skills: [UsableSkill], codeOn: Bool, userTexts: [String]) -> [String] {
        guard !skills.isEmpty else { return [] }
        if codeOn { return ["read_skill", "create_skill"] }
        let mentionable = Set(skills.filter(\.mentionable).map(\.name))
        guard !mentionable.isEmpty,
              let pattern = try? NSRegularExpression(
                  pattern: #"(^|\s)@([a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?)(?=$|\s|[.,;:!?)](?:$|\s))"#
              ) else { return [] }
        let mentioned = userTexts.contains { text in
            pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).contains { match in
                Range(match.range(at: 2), in: text).map { mentionable.contains(String(text[$0])) } ?? false
            }
        }
        return mentioned ? ["read_skill"] : []
    }
}
