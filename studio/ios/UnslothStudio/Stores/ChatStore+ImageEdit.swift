// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A picture OpenAI's hosted image generation made, picked for the next
/// message to change: the web app's `PendingImageEditReference`.
struct ImageEditReference: Equatable {
    let threadID: String
    let callID: String
    let responseID: String?
    let reasoningItem: JSONValue?

    /// Only a call that kept OpenAI's ids for its picture can be edited.
    init?(call: ToolCall, threadID: String) {
        // Gemini's calls can carry the picture itself: not parsed for nothing.
        guard call.name == "image_generation", call.arguments.contains("openai_image_generation_call_id") else {
            return nil
        }
        let arguments = call.argumentValues
        guard let id = arguments["openai_image_generation_call_id"].string, !id.isEmpty else { return nil }
        self.threadID = threadID
        callID = id
        responseID = arguments["openai_response_id"].string.flatMap { $0.isEmpty ? nil : $0 }
        reasoningItem = arguments["openai_reasoning_item"].isNull ? nil : arguments["openai_reasoning_item"]
    }

    /// The question as the web app words an edit.
    static func request(_ change: String) -> String {
        "Use the selected generated image as the reference and apply this edit: \(change). Preserve everything else exactly."
    }

    /// The assistant turn that goes just before the question
    /// (`toOpenAIImageEditReferenceMessage`), so the server continues the
    /// response that made the picture.
    var message: [String: Any] {
        var content: [[String: Any]] = []
        if let reasoning = reasoningPart { content.append(reasoning) }
        var picture: [String: Any] = ["type": "image_generation_call", "id": callID]
        if let responseID { picture["response_id"] = responseID }
        content.append(picture)
        return ["role": "assistant", "content": content]
    }

    /// The reasoning item as the web app keeps it (`normalizeOpenAIReasoningItem`).
    private var reasoningPart: [String: Any]? {
        guard let item = reasoningItem, item["type"].string == "reasoning",
              let id = item["id"].string, !id.isEmpty else { return nil }
        let summary: [[String: Any]] = item["summary"].array.compactMap { part in
            guard part["type"].string == "summary_text", let text = part["text"].string else { return nil }
            return ["type": "summary_text", "text": text]
        }
        var part: [String: Any] = ["type": "reasoning", "id": id, "summary": summary]
        if let status = item["status"].string, ["in_progress", "completed", "incomplete"].contains(status) {
            part["status"] = status
        }
        return part
    }
}

extension ChatStore {
    /// The selected model can change a picture it made: OpenAI's hosted
    /// image generation, the one whose response the server continues.
    var canEditImages: Bool { makesImagesHosted && cloudModel?.usesOpenAIHostedResponses == true }

    /// Puts the picture above the composer for the next message to change.
    func editImage(_ reference: ImageEditReference) {
        guard reference.threadID == currentThreadID else { return }
        guard canEditImages else {
            banner = "Image editing is unavailable. Select an OpenAI image-generation model, then retry the edit."
            return
        }
        imageEdit = reference
    }

    /// Sends the change to the picture above the composer, worded as the
    /// web app words it, with Images on. Returns whether it was accepted.
    @discardableResult
    func sendImageEdit(_ text: String, images: [PendingImage], documents: [MessageAttachment]) -> Bool {
        let change = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let edit = imageEdit, !change.isEmpty, canSend else { return false }
        guard currentThread?.id == edit.threadID, canEditImages else {
            imageEdit = nil
            banner = "Image editing is unavailable. Select an OpenAI image-generation model, then retry the edit."
            return false
        }
        setTool(.images, on: true)
        guard send(text: ImageEditReference.request(change), images: images, documents: documents, imageEdit: edit) else {
            return false
        }
        imageEdit = nil
        return true
    }
}
