// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A Deep Research run as the server reports it (`/api/chat/research-runs`).
/// The server plans, searches and writes the report on its own; the finished
/// report and its sources are stored in the chat as the reply.
struct ResearchRun: Equatable, Sendable {
    struct Step: Equatable, Sendable, Codable {
        var title: String
        var query: String
    }

    /// One action the run has taken or is taking.
    struct Action: Equatable, Sendable {
        var position: Int
        var title: String
        var input: String
        /// "search" or "fetch".
        var kind: String
        /// "pending", "queued", "running", "completed" or "failed".
        var status: String

        /// The page a read goes to.
        var page: SourceLink? {
            guard kind == "fetch", let url = SourceLink.safeURL(input) else { return nil }
            return SourceLink(id: url.absoluteString, url: url, title: title, snippet: nil)
        }
    }

    /// A web page the run gathered, with the action that found it.
    struct Source: Equatable, Sendable {
        var stepPosition: Int?
        var link: SourceLink
    }

    /// An action of the activity list, with the web pages it found.
    struct Activity: Equatable, Identifiable {
        var action: Action
        var pages: [SourceLink]
        var id: Int { action.position }
    }

    var id: String
    var threadID: String
    var userMessageID: String
    var assistantMessageID: String?
    var status: String
    var planTitle: String?
    var planSteps: [Step] = []
    var planRevision: Int
    var planHash: String?
    /// How many steps an edited plan may have.
    var maxPlanSteps: Int
    var actions: [Action] = []
    var sources: [Source] = []
    /// Passages from the chat's documents, and what MCP tools returned, as
    /// the web app groups them under the report.
    var documentSources: [KnowledgeSource] = []
    var mcpSources: [KnowledgeSource] = []
    /// Web pages and documents the run has gathered.
    var sourceCount: Int
    var error: String?
    var retryCount: Int
    var lastEventSeq: Int
    var createdAt: Date?
    var completedAt: Date?

    init?(json: JSONValue) {
        guard let id = json["id"].string, let threadID = json["threadId"].string,
              let status = json["status"].string else { return nil }
        self.id = id
        self.threadID = threadID
        self.status = status
        userMessageID = json["userMessageId"].string ?? ""
        assistantMessageID = json["assistantMessageId"].string
        let plan = json["plan"]
        planTitle = plan["title"].string
        planSteps = plan["steps"].array.compactMap { step in
            guard let title = step["title"].string else { return nil }
            return Step(title: title, query: step["query"].string ?? "")
        }
        planRevision = json["planRevision"].int ?? 0
        planHash = json["planHash"].string
        maxPlanSteps = min(json["config"]["budgets"]["maxSteps"].int ?? ResearchPlanDraft.stepLimit, ResearchPlanDraft.stepLimit)
        actions = json["steps"].array.compactMap { step in
            guard let position = step["position"].int else { return nil }
            let input = step["input"].string ?? step["query"].string ?? ""
            return Action(
                position: position,
                title: step["title"].string ?? "",
                input: input,
                // A step has no result until it ends; meanwhile a read is
                // told by its input, a link.
                kind: step["result"]["action"].string ?? (SourceLink.safeURL(input) == nil ? "search" : "fetch"),
                status: step["status"].string ?? "pending"
            )
        }
        sources = json["sources"].array.compactMap { source in
            guard let raw = source["url"].string, let url = SourceLink.safeURL(raw) else { return nil }
            let link = SourceLink(id: raw, url: url, title: source["title"].string ?? "", snippet: source["snippet"].string)
            return Source(stepPosition: source["stepPosition"].int, link: link)
        }
        for (index, source) in json["documentSources"].array.enumerated() {
            var row = source.object ?? [:]
            row["text"] = row["snippet"]
            if row["kind"]?.string == "mcp" {
                // An MCP result is no document the server can open.
                row["documentId"] = nil
                mcpSources.append(KnowledgeSource(row: .object(row), index: index))
            } else {
                documentSources.append(KnowledgeSource(row: .object(row), index: index))
            }
        }
        // A document counts once, however many of its passages were used.
        let documents = Set((documentSources + mcpSources).map(\.documentKey))
        sourceCount = json["sources"].array.count + documents.count
        error = json["error"].string
        retryCount = json["retryCount"].int ?? 0
        lastEventSeq = json["lastEventSeq"].int ?? 0
        createdAt = Date(milliseconds: json["createdAt"].double)
        completedAt = Date(milliseconds: json["completedAt"].double)
    }

    var isTerminal: Bool { ["completed", "failed", "cancelled"].contains(status) }

    /// The server takes a retry of a stopped or failed run.
    var canRetry: Bool { status == "failed" || status == "cancelled" }

    /// A stopped run leaves Deep Research on offer in its chat; one that
    /// finished or failed uses it up, as the server counts it.
    var spendsChat: Bool { status == "completed" || status == "failed" }

    /// The run's state in the web app's words.
    var statusTitle: String {
        switch status {
        case "planning": return "Planning"
        case "awaiting_approval": return "Review plan"
        case "queued": return "Queued"
        case "running": return "Researching"
        case "paused": return "Paused"
        case "cancelling": return "Stopping"
        case "cancelled": return "Stopped"
        case "completed": return "Complete"
        default: return "Failed"
        }
    }

    /// The heading of a run that ended, as the web app's.
    var outcomeTitle: String {
        let count = "\(sourceCount) \(sourceCount == 1 ? "source" : "sources")"
        switch status {
        case "completed": return "Deep research completed · \(count)"
        case "failed": return "Deep research failed · \(count)"
        default: return "Deep research stopped · \(count)"
        }
    }

    /// What the run searched and read, in order, as the web app's activity
    /// lists it. Steps of the plan not started yet are left out.
    var timeline: [Activity] {
        actions.filter { $0.status != "pending" && $0.status != "queued" }.map { action in
            var action = action
            // A run that was stopped or failed leaves the step it was on
            // marked running; it ended with the run.
            if isTerminal, action.status == "running" { action.status = status }
            return Activity(action: action, pages: sources.filter { $0.stepPosition == action.position }.map(\.link))
        }
    }

    /// What the run is doing right now: the action it is taking, else what
    /// its live events last reported, else what its state implies.
    func activity(live: String?) -> String {
        if let action = actions.last(where: { $0.status == "running" }) {
            let verb = action.kind == "fetch" ? "Reading" : "Searching"
            let target = action.input.isEmpty ? action.title : action.input
            return target.isEmpty ? verb : "\(verb) \(target)"
        }
        if let live { return live }
        switch status {
        case "planning": return "Building a research plan"
        case "queued": return "Waiting to start"
        case "cancelling": return "Stopping safely"
        default: return planTitle ?? "Investigating your question"
        }
    }

    /// Elapsed time, sources and steps, as the web app's summary line.
    func progressSummary(now: Date) -> String {
        var parts = [Self.elapsed(from: createdAt ?? now, to: completedAt ?? now)]
        if sourceCount > 0 { parts.append("\(sourceCount) \(sourceCount == 1 ? "source" : "sources")") }
        let finished = actions.filter { $0.status == "completed" || $0.status == "failed" }.count
        if !isTerminal, let active = actions.first(where: { $0.status == "running" }) {
            parts.append("step \(active.position + 1)")
        } else if finished > 0 {
            parts.append("\(finished) \(finished == 1 ? "step" : "steps")")
        }
        return parts.joined(separator: " · ")
    }

    static func elapsed(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start).rounded()))
        guard seconds >= 60 else { return "\(seconds)s" }
        let rest = seconds % 60
        return rest == 0 ? "\(seconds / 60)m" : "\(seconds / 60)m \(rest)s"
    }

    /// The title of a model call the run is making, from its `phase` events.
    static func phaseTitle(_ phase: String?) -> String {
        switch phase {
        case "planning": return "Planning an approach"
        case "synthesis_audit": return "Checking the evidence"
        case "synthesis", "synthesis_recovery": return "Writing the report"
        case "decision": return "Choosing the next step"
        default: return "Working"
        }
    }

    /// A newer report of the same run: a retry or a new question restarts
    /// its event count, so the attempt is compared first.
    func isNewer(than other: ResearchRun) -> Bool {
        retryCount != other.retryCount ? retryCount > other.retryCount : lastEventSeq >= other.lastEventSeq
    }
}

/// One event of a run's log, read off the main actor: most events carry a
/// snapshot of the whole run, which can be hundreds of kilobytes.
struct ResearchEvent: Sendable {
    var name: String
    var run: ResearchRun?
    var phase: String?
    var label: String?

    /// `nil` for an event that is not read: the run's thinking and report
    /// text are not shown while it runs, so those are skipped unparsed.
    init?(_ event: ServerSentEvent) {
        let name = event.event ?? ""
        guard name != "reasoning.updated", name != "report.updated",
              let data = event.data.data(using: .utf8), let frame = try? JSONValue(data: data) else { return nil }
        self.name = name
        run = ResearchRun(json: frame["run"])
        phase = frame["phase"].string
        label = frame["label"].string
    }
}

// MARK: - Editing the plan

/// The plan as the user edited it before approving, as the web app's plan
/// review: the title and each step's title and search query, in order.
struct ResearchPlanDraft: Equatable, Sendable, Codable {
    /// The server's `ResearchPlan` limits, in Unicode scalars.
    static let titleLimit = 200
    static let queryLimit = 500
    static let stepLimit = 30

    var title: String
    var steps: [ResearchRun.Step]
    /// The plan revision it edits: a plan the server replaced drops it.
    var revision: Int

    init(_ run: ResearchRun) {
        title = run.planTitle ?? ""
        steps = run.planSteps
        revision = run.planRevision
    }

    init(title: String, steps: [ResearchRun.Step], revision: Int) {
        self.title = title
        self.steps = steps
        self.revision = revision
    }

    /// The server takes no empty title or query.
    var isComplete: Bool {
        !Self.isBlank(title) && !steps.isEmpty
            && !steps.contains { Self.isBlank($0.title) || Self.isBlank($0.query) }
    }

    /// The body of `PUT /api/chat/research-runs/{id}/plan`'s `plan`.
    var json: [String: Any] {
        ["title": title, "steps": steps.map { ["title": $0.title, "query": $0.query] }]
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Starting a run

enum ResearchRequest {
    /// The opening of the deep_research tool's result: the tool ran and the
    /// server expects the client to start the run.
    static let startedMarker = "Deep Research has started"
    /// `CreateResearchRun.question` takes at most this many characters.
    static let questionLimit = 2000
    /// `CreateResearchRun.instructions` takes at most this many characters.
    static let instructionsLimit = 32_000

    /// The question a reply handed off to Deep Research: `nil` when it did
    /// not, empty when the user's own message is the question.
    static func handedOffQuestion(in parts: [MessagePart]) -> String? {
        for case .toolCall(let call) in parts where call.name == "deep_research" {
            guard call.result?.hasPrefix(startedMarker) == true else { continue }
            let arguments = call.arguments.data(using: .utf8).flatMap { try? JSONValue(data: $0) } ?? .null
            let question = (arguments["question"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return clipped(question, to: questionLimit)
        }
        return nil
    }

    /// Cut to `limit` Unicode scalars, which is how the server counts.
    static func clipped(_ text: String, to limit: Int) -> String {
        guard text.unicodeScalars.count > limit else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.prefix(limit))
        return String(scalars)
    }

    /// A Hub repo id names the quantization it was loaded with, so a run
    /// lasting longer than this load still asks for the same files.
    static func pinnedCheckpoint(_ checkpoint: String, variant: String?) -> String {
        guard let variant, !variant.isEmpty,
              checkpoint.range(of: #"^[^/:\\\s]+/[^/:\\\s]+$"#, options: .regularExpression) != nil else {
            return checkpoint
        }
        return "\(checkpoint):\(variant)"
    }

    /// The research choices the web app keeps with the account: time per
    /// model request, website access and MCP search sources.
    static func accountFields(_ settings: JSONValue) -> [String: Any] {
        var timeout = settings["researchModelTimeoutSeconds"].int ?? 0
        if timeout != 0, !(10...(365 * 24 * 3600)).contains(timeout) { timeout = 0 }
        let policy = settings["researchWebsitePolicy"]
        var fields: [String: Any] = [
            "budgets": ["modelTimeoutSeconds": timeout],
            "websitePolicy": [
                "allowedDomains": policy["allowedDomains"].stringArray,
                "blockedDomains": policy["blockedDomains"].stringArray,
            ],
        ]
        var seen = Set<String>()
        let sources: [[String: String]] = settings["researchMcpSources"].array.compactMap { source in
            guard let server = source["serverId"].string, (1...200).contains(server.count),
                  let tool = source["tool"].string, (1...500).contains(tool.count),
                  seen.insert(server + "\u{0}" + tool).inserted else { return nil }
            return ["serverId": server, "tool": tool]
        }
        if !sources.isEmpty { fields["mcpSources"] = Array(sources.prefix(20)) }
        return fields
    }
}

extension ChatMessage {
    /// The reply as shown, without the deep_research call that handed the
    /// question off: the run is the answer, and the call's result is a note
    /// to the model, not to the reader.
    var hidingResearchHandoff: ChatMessage {
        var shown = self
        shown.parts.removeAll {
            guard case .toolCall(let call) = $0, call.name == "deep_research" else { return false }
            return researchRunID != nil || call.result?.hasPrefix(ResearchRequest.startedMarker) == true
        }
        return shown.parts.count == parts.count ? self : shown
    }
}
