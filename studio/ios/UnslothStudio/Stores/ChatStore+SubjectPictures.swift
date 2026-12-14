// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import UIKit

// Small models often list things ("the top 5 …") without asking for their
// pictures. As in the web app, once such a reply ends, the server looks up
// a picture for each name the answer lists and shows none of, and the
// result is saved with the reply as one more `web_search` call (`image_queries`),
// so both apps place the pictures under the names.
extension ChatStore {
    /// Whether a reply sent with `payload` may have its pictures looked up,
    /// as the web app decides: the server's own model with web search on,
    /// no tool call held for approval, and nothing private in the
    /// conversation (retrieval, documents, pictures).
    static func mayLookUpPictures(payload: [String: Any], history: [ChatMessage]) -> Bool {
        payload["provider_id"] == nil
            && (payload["enabled_tools"] as? [String])?.contains("web_search") == true
            && payload["rag_scope"] == nil
            && payload["confirm_tool_calls"] as? Bool != true
            && !history.contains(where: usesPrivateContent)
    }

    /// The web app's `messagesUsePrivateContent`. Every attachment counts,
    /// and so does a file part, whose type (it may be a video) is not kept.
    private static func usesPrivateContent(_ message: ChatMessage) -> Bool {
        !message.imageSources.isEmpty || !message.attachments.isEmpty
            || message.parts.contains { part in
                if case .file = part { return true }
                return searchesDocuments(part)
            }
    }

    private static func searchesDocuments(_ part: MessagePart) -> Bool {
        if case .toolCall(let call) = part { return call.name == "search_knowledge_base" }
        return false
    }

    /// `finished` with the pictures looked up for the names it lists, or
    /// as it is. Called once the finished reply is on screen and before it
    /// is saved; bounded to 15 seconds, and stopped when its chat is left
    /// or the chat starts another reply. A server without the lookup, or
    /// with search pictures off, refuses it and nothing changes.
    func addingSubjectPictures(to finished: ChatMessage, of reply: ReplyFollower, completed: Bool) async -> ChatMessage {
        // A follow-up waiting to go out starts the next reply at once; in
        // the background the lookup would hold back the reply's notification.
        guard reply.looksUpPictures, completed, accountChatDefaults.searchImages,
              finished.incompleteReason == nil, finished.errorText == nil,
              owns(reply), reply.threadID == currentThreadID, !deletedThreadIDs.contains(reply.threadID),
              followUps.entries[reply.threadID] == nil, UIApplication.shared.applicationState != .background,
              ResearchRequest.handedOffQuestion(in: finished.parts) == nil,
              !finished.parts.contains(where: Self.searchesDocuments) else { return finished }
        let subjects = ListSubjects.missing(in: finished.text, shown: finished.searchImageList)
        guard !subjects.isEmpty else { return finished }

        let lookup = Task { [api] in
            try await api.send("POST", "/api/inference/search-images/lookup", body: ["subjects": subjects], timeout: 15)
        }
        reply.pictureLookup = lookup
        let deadline = Task {
            try await Task.sleep(for: .seconds(15))
            lookup.cancel()
        }
        let json = try? await withTaskCancellationHandler {
            try await lookup.value
        } onCancel: {
            lookup.cancel()
        }
        deadline.cancel()
        reply.pictureLookup = nil
        guard let json, owns(reply), reply.threadID == currentThreadID else { return finished }

        // The model never asked for these, so an off-topic hit is dropped, not shown.
        let images = json["images"].array.filter {
            ToolEnvelope.isSearchImage($0) && ListSubjects.titleNamesSubject($0["subject"].string, title: $0["title"].string ?? "")
        }
        guard !images.isEmpty else { return finished }
        let text = json["text"].string ?? ""
        let arguments = (try? JSONSerialization.data(withJSONObject: ["image_queries": subjects]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        var call = ToolCall(
            id: "auto-images-\(UUID().uuidString.lowercased())", name: "web_search", arguments: arguments, result: text
        )
        call.resultObject = .object(["text": .string(text), "webImages": .array(images)])
        var withPictures = finished
        withPictures.parts.append(.toolCall(call))
        reply.message = withPictures
        showUpdate(withPictures)
        return withPictures
    }

    /// Stops the picture lookups of replies in `threadID`, or in every chat.
    func cancelPictureLookups(in threadID: String? = nil) {
        for reply in settlingReplies.values where threadID == nil || reply.threadID == threadID {
            reply.pictureLookup?.cancel()
        }
    }
}
