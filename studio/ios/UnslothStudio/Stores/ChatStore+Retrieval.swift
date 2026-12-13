// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Retrieval: the model searches the chat's documents, a knowledge base or
/// its project's documents through the server's search_knowledge_base tool.
/// A chat stores its choice in its settings, where the web app keeps it.
extension ChatStore {
    /// Retrieval runs in Studio's tool loop, so it needs a model that can use it.
    var canChooseRetrieval: Bool { canSearchWeb && tools.retrievalAvailable }

    /// A chat's choice; a chat not started yet uses the one made for it here.
    /// A knowledge base deleted since it was chosen falls back to the chat's
    /// documents, as in the web app.
    func retrieval(forThread threadID: String?) -> RetrievalChoice {
        var choice = tools.newChatRetrieval
        if let threadID {
            let stored = threads.first { $0.id == threadID }?.settings?.values
            choice = RetrievalChoice(
                enabled: stored?["ragEnabled"]?.bool,
                source: stored?["ragSource"],
                fallback: accountChatDefaults.retrieval["ragSource"]
            )
        }
        if case .knowledgeBase(let id) = choice, let bases = tools.knowledgeBases, !bases.contains(where: { $0.id == id }) {
            return .thread
        }
        return choice
    }

    var openChatRetrieval: RetrievalChoice { retrieval(forThread: currentThread?.id) }

    func setRetrieval(_ choice: RetrievalChoice) {
        if let thread = currentThread {
            updateSettings(choice.settingsChanges, ofThread: thread.id)
        } else {
            tools.newChatRetrieval = choice
        }
    }

    /// The `rag_scope` of a request, as the web app sends it; `nil` when
    /// neither the chat nor its project retrieves.
    func retrievalScope(threadID: String) -> [String: Any]? {
        let choice = retrieval(forThread: threadID)
        let project = projectID(ofThread: threadID)
        let projectSources = project.flatMap { settingsWrites.instructions.projects[$0]?.hasSources } ?? false
        guard choice != .off || projectSources else { return nil }

        var scope: [String: Any] = [:]
        switch choice {
        case .knowledgeBase(let id): scope["kb_id"] = id
        case .thread: scope["thread_id"] = threadID
        case .off: break
        }
        if projectSources, let project { scope["project_id"] = project }
        let stored = threads.first { $0.id == threadID }?.settings?.values
        let tuning = RetrievalTuning().merging(accountChatDefaults.retrieval).merging(stored)
        scope["default_top_k"] = tuning.topK
        scope["mode"] = tuning.mode
        scope["autoinject"] = tuning.injects(model: cloudModel?.modelID ?? status?.activeModel ?? "")
        scope["autoinject_min_score"] = tuning.autoInjectMinScore
        if tuning.autoInject == "off" { scope["whole_doc"] = false }
        // What the loaded model can hold, so retrieved text fits; a provider's is unknown.
        if cloudModel == nil, let length = status?.contextLength { scope["context_length"] = length }
        return scope
    }
}
