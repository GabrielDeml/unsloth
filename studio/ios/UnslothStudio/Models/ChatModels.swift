// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import UIKit

// MARK: - Threads

struct ChatThread: Identifiable, Equatable {
    var id: String
    var title: String
    var modelID: String
    var archived: Bool
    var createdAt: Date
    var updatedAt: Date
    /// Compare-mode chats come from the web UI; they are listed read-write.
    var pairID: String?
    /// A compare chat's side: "base" or "model1" on the left, "lora" or "model2" on the right.
    var modelType: String?
    /// The project the chat belongs to, which adds its instructions and documents.
    var projectID: String?
    /// Snoozed in the web app: hidden until this time, or until a run ends.
    var sleepUntil: Date?
    var sleepsUntilRunEnds = false
    /// The quantization the chat's model was last used with, for GGUF models.
    var modelGgufVariant: String?
    /// The chat's own system prompt, sampling values and thinking settings.
    var settings: ThreadSettings?
    /// A fork's source chat, and the last message it copied from there.
    var forkedFromThreadID: String?
    var forkBoundaryMessageID: String?
    /// A copy of another chat, and a chat a scheduled task wrote: the web
    /// app marks both in its chat list.
    var isFork: Bool { forkedFromThreadID != nil }
    var isFromScheduledTask = false

    static let untitled = "New Chat"

    /// The id of the chat's row in the list: both panes of a compare chat
    /// share one row, named by their pair, as in the web sidebar.
    var rowID: String { pairID ?? id }

    func isAsleep(at now: Date) -> Bool {
        sleepsUntilRunEnds || (sleepUntil.map { $0 > now } ?? false)
    }

    init(id: String = UUID().uuidString.lowercased(), title: String = ChatThread.untitled, modelID: String) {
        self.id = id
        self.title = title
        self.modelID = modelID
        self.archived = false
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    init?(json: JSONValue) {
        guard let id = json["id"].string else { return nil }
        self.id = id
        let rawTitle = json["title"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        title = rawTitle.isEmpty ? ChatThread.untitled : rawTitle
        modelID = json["modelId"].string ?? ""
        modelGgufVariant = json["modelGgufVariant"].string
        settings = ThreadSettings(json: json["settings"])
        archived = json["archived"].bool ?? false
        createdAt = Date(milliseconds: json["createdAt"].double) ?? Date()
        // Ordered by last activity like the web list: a rename or move
        // (`modifiedAt`) does not bring a chat to the top.
        let activity = Date(milliseconds: json["updatedAt"].double) ?? createdAt
        pairID = json["pairId"].string.flatMap { $0.isEmpty ? nil : $0 }
        modelType = json["modelType"].string
        projectID = json["projectId"].string.flatMap { $0.isEmpty ? nil : $0 }
        forkedFromThreadID = json["forkedFromThreadId"].string.flatMap { $0.isEmpty ? nil : $0 }
        forkBoundaryMessageID = json["forkBoundaryMessageId"].string.flatMap { $0.isEmpty ? nil : $0 }
        isFromScheduledTask = !(json["scheduledTaskId"].string ?? "").isEmpty
        let sleepUntil = Date(milliseconds: json["sleepUntil"].double)
        let sleepsUntilRunEnds = json["sleepEvent"].string != nil
        self.sleepUntil = sleepUntil
        self.sleepsUntilRunEnds = sleepsUntilRunEnds
        // A chat that woke from a snooze counts as active since it woke; one
        // still asleep keeps its own last activity.
        if let sleepUntil, !sleepsUntilRunEnds, sleepUntil <= Date() {
            updatedAt = max(activity, sleepUntil)
        } else {
            updatedAt = activity
        }
    }

    /// Body for `POST /api/chat/threads` (upsert).
    var creationPayload: [String: Any] {
        var payload: [String: Any] = [
            "id": id,
            "title": title,
            "modelType": "base",
            "modelId": modelID,
            "archived": archived,
            "createdAt": createdAt.milliseconds,
            "updatedAt": updatedAt.milliseconds,
        ]
        if let modelGgufVariant { payload["modelGgufVariant"] = modelGgufVariant }
        if let projectID { payload["projectId"] = projectID }
        if let settings, !settings.isEmpty { payload["settings"] = settings.values.mapValues(\.any) }
        return payload
    }
}

// MARK: - Messages

enum MessageRole: String {
    case user, assistant, system
}

struct ToolCall: Equatable, Identifiable {
    var id: String
    var name: String
    var arguments: String
    var result: String?
    /// Set while the server holds the call until the user allows or denies
    /// it. Transient: never saved with the message.
    var approvalID: String?
    /// The result as stored when it is not plain text: the web app's
    /// structured shape (`{text, images, sessionId, files}` and others),
    /// written back unchanged. `result` holds its text.
    var resultObject: JSONValue?
    /// Where the call came from (an MCP server, say), as the server sent it.
    var provenance: JSONValue?
    /// Output the call printed while running. Transient.
    var liveOutput = ""
    /// What the server asks before sharing the user's image with a tool.
    /// Such a call is never allowed automatically. Transient.
    var imageDisclosure: String?
    /// What a call waiting for approval could reach inside the server's OS
    /// sandbox once allowed. Transient.
    var sandboxNote: String?
    /// Why the server asks before a computer-use call. Transient.
    var computerUseNote: String?
    /// The one app a computer-use call asks about when nothing else makes
    /// it ask, which "Always allow" can add to the account's apps. Transient.
    var computerUseApp: String?
}

enum MessagePart: Equatable {
    case text(String)
    case reasoning(String)
    case toolCall(ToolCall)
    /// A data URL or remote URL.
    case image(String)
    case file(name: String)
}

struct MessageAttachment: Equatable, Identifiable {
    var id: String
    var name: String
    var contentType: String
    /// `data:` URL for images.
    var dataURL: String?
    /// Extracted text of a document or pasted-text attachment made in the web app.
    var text: String?
    /// The record as the server returned it. Written back unchanged, so an
    /// attachment kind the phone does not model survives an edit made here.
    var raw: JSONValue?
    /// The document's original file on the server, for the code sandbox.
    var original: AttachmentOriginal?

    var isImage: Bool { contentType.hasPrefix("image/") }
}

struct GenerationStats: Equatable {
    var tokensPerSecond: Double?
    var completionTokens: Int?
    var promptTokens: Int?
    var durationSeconds: Double?
    var reasoningSeconds: Double?
    /// Thinking time of each reasoning block, as the web app saves it; empty
    /// when only a total is known.
    var reasoningDurations: [Double?] = []
    var finishReason: String?
}

struct ChatMessage: Identifiable, Equatable {
    var id: String
    var threadID: String
    var parentID: String?
    var role: MessageRole
    var parts: [MessagePart]
    var attachments: [MessageAttachment] = []
    var createdAt: Date
    var stats: GenerationStats?
    /// Raw llama.cpp timings, saved back in the shape the web UI reads.
    var serverTimings: JSONValue?
    /// Why the reply ended early (`metadata.incomplete.reason`): "cancelled",
    /// "interrupted", "length", and the other reasons the web app writes.
    var incompleteReason: String?
    /// The server-owned run that writes this reply, while no client has saved
    /// its final text yet.
    var unsettledRunID: String?
    /// The Deep Research run that writes this reply.
    var researchRunID: String?
    /// Which model wrote the reply, as the web app records it.
    var modelStamp: ModelStamp?
    /// When the reply finished, where the web app recorded it.
    var finishedAt: Date?
    /// Source parts saved with the reply (see `sources`).
    var storedSources: [SourceLink] = []
    /// How full the model's context was after this reply.
    var contextUsage: ContextUsage?
    /// Older turns the server left out of the model's context for this reply
    /// (`metadata.contextTruncation`), and where in the reply that happened
    /// (`metadata.compactionMarkers`), kept as the web app stores them.
    var contextTruncation: JSONValue?
    var compactionMarkers: JSONValue?
    /// What the message is in a chat made with the web app's characters
    /// ("opening", "turn" or "reply"); `nil` in ordinary chats.
    var roleplayKind: String?
    /// The character who said a character-chat reply, as the web app recorded it.
    var speakerName: String?
    /// The scheduled task whose run wrote this message (`metadata.scheduledTask`).
    var scheduledTaskID: String?
    /// Imported without a real time (`metadata.createdAtEstimated`), so
    /// `createdAt` is a guess the web app does not show.
    var createdAtIsEstimated = false
    /// The web app's `responseDetails` and `timing` records, read for the
    /// details sheet only.
    var responseDetails: JSONValue?
    var streamTiming: JSONValue?

    // Transient, never persisted.
    var isStreaming = false
    var errorText: String?
    /// What the server is doing right now ("Searching the web…").
    var activity: String?
    /// The server's latest decode speed while the reply streams.
    var liveTokensPerSecond: Double?

    init(
        id: String = UUID().uuidString.lowercased(),
        threadID: String,
        parentID: String?,
        role: MessageRole,
        parts: [MessagePart],
        attachments: [MessageAttachment] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.threadID = threadID
        self.parentID = parentID
        self.role = role
        self.parts = parts
        self.attachments = attachments
        self.createdAt = createdAt
    }

    /// Visible answer text (text parts joined).
    var text: String {
        parts.compactMap { part -> String? in
            if case .text(let value) = part { return value }
            return nil
        }.joined(separator: "\n\n")
    }

    var reasoning: String {
        parts.compactMap { part -> String? in
            if case .reasoning(let value) = part { return value }
            return nil
        }.joined(separator: "\n\n")
    }

    var imageSources: [String] {
        let inline = parts.compactMap { part -> String? in
            if case .image(let value) = part { return value }
            return nil
        }
        return attachments.compactMap { $0.isImage ? $0.dataURL : nil } + inline
    }

    /// A turn the web app writes to start a character chat or to ask a
    /// character to speak. It reaches the model but is never shown.
    var isHiddenRoleplayTurn: Bool {
        role == .user && (roleplayKind == "opening" || roleplayKind == "turn")
    }

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && reasoning.isEmpty && imageSources.isEmpty
            && !parts.contains { if case .toolCall = $0 { return true } else { return false } }
    }

    // MARK: Decoding (assistant-ui message format, as stored by the web UI)

    init?(json: JSONValue) {
        guard let id = json["id"].string,
              let threadID = json["threadId"].string,
              let role = MessageRole(rawValue: json["role"].string ?? "") else { return nil }
        self.id = id
        self.threadID = threadID
        self.role = role
        parentID = json["parentId"].string
        createdAt = Date(milliseconds: json["createdAt"].double) ?? Date()

        var parts: [MessagePart] = []
        var sources: [SourceLink] = []
        if let text = json["content"].string {
            parts.append(.text(text))
        }
        for part in json["content"].array {
            switch part["type"].string {
            case "text":
                if let text = part["text"].string, !text.isEmpty { parts.append(.text(text)) }
            case "reasoning":
                if let text = part["text"].string, !text.isEmpty { parts.append(.reasoning(text)) }
            case "tool-call":
                // As the web app: an empty argsText means "use args".
                let arguments = part["argsText"].string.flatMap { $0.isEmpty ? nil : $0 }
                    ?? Self.compactJSON(part["args"])
                    ?? ""
                let result = part["result"]
                var call = ToolCall(
                    id: part["toolCallId"].string ?? UUID().uuidString,
                    name: part["toolName"].string ?? "tool",
                    arguments: arguments,
                    // A generated image has no text; the card shows the picture.
                    result: result.string ?? result["text"].string
                        ?? (result["image_b64"].string != nil ? "" : Self.compactJSON(result))
                )
                if result.object != nil { call.resultObject = result }
                if !part["provenance"].isNull { call.provenance = part["provenance"] }
                parts.append(.toolCall(call))
            case "source":
                if let source = SourceLink(part: part) { sources.append(source) }
            case "image":
                if let source = part["image"].string { parts.append(.image(source)) }
            case "file":
                parts.append(.file(name: part["filename"].string ?? part["name"].string ?? "File"))
            default:
                break
            }
        }
        self.parts = parts
        storedSources = sources

        attachments = json["attachments"].array.compactMap { item in
            guard let id = item["id"].string else { return nil }
            let image = item["content"].array.first { $0["type"].string == "image" }?["image"].string
            // Joined as the web app joins text parts when it sends the turn.
            let text = item["content"].array
                .compactMap { $0["type"].string == "text" ? $0["text"].string : nil }
                .joined(separator: "\n")
            return MessageAttachment(
                id: id,
                name: item["name"].string ?? "Attachment",
                contentType: item["contentType"].string ?? (image != nil ? "image/jpeg" : "application/octet-stream"),
                dataURL: image,
                text: text.isEmpty ? nil : text,
                raw: item,
                original: AttachmentOriginal(json: item["original"])
            )
        }

        let metadata = json["metadata"]
        incompleteReason = metadata["incomplete"]["reason"].string
        unsettledRunID = Self.unsettledRun(in: metadata)
        researchRunID = metadata["researchRunId"].string
        modelStamp = ModelStamp(metadata: metadata)
        finishedAt = Self.finishedAt(in: metadata)
        contextUsage = ContextUsage(json: metadata["contextUsage"])
        if metadata["contextTruncation"].object != nil { contextTruncation = metadata["contextTruncation"] }
        if !metadata["compactionMarkers"].array.isEmpty { compactionMarkers = metadata["compactionMarkers"] }
        roleplayKind = Self.roleplayKind(in: metadata)
        if roleplayKind == "reply" {
            speakerName = Self.roleplayRecord(in: metadata)["speakerName"].string
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        scheduledTaskID = (metadata["scheduledTask"]["taskId"].string ?? metadata["custom"]["scheduledTask"]["taskId"].string)
            .flatMap { $0.isEmpty ? nil : $0 }
        createdAtIsEstimated = json["createdAt"].double == nil || metadata["createdAtEstimated"].bool == true
        if metadata["responseDetails"].object != nil { responseDetails = metadata["responseDetails"] }
        if metadata["timing"].object != nil { streamTiming = metadata["timing"] }
        let timings = metadata["serverTimings"]
        if !timings.isNull {
            serverTimings = timings
            stats = GenerationStats(
                tokensPerSecond: GenerationStats.shownRate(timings),
                completionTokens: timings["predicted_n"].int,
                promptTokens: timings["prompt_n"].int,
                durationSeconds: timings["predicted_ms"].double.map { $0 / 1000 },
                reasoningSeconds: Self.reasoningSeconds(in: metadata),
                finishReason: metadata["incomplete"]["reason"].string ?? metadata["stopReason"].string
            )
        } else if let seconds = Self.reasoningSeconds(in: metadata) {
            stats = GenerationStats(
                reasoningSeconds: seconds,
                finishReason: metadata["incomplete"]["reason"].string ?? metadata["stopReason"].string
            )
        }
        stats?.reasoningDurations = metadata["reasoningDurations"].array.map(\.double)
    }

    /// The run id of a reply the server is still writing, or one that ended
    /// without any client saving the result. Same rule as the web app: a
    /// follower that gave up on an unfinished run leaves it alone.
    private static func unsettledRun(in metadata: JSONValue) -> String? {
        guard let runID = metadata["generationRunId"].string else { return nil }
        let terminal = ["cancelled", "completed", "failed"].contains(metadata["generationStatus"].string ?? "")
        if metadata["generationLocallyInterrupted"].bool == true, !terminal { return nil }
        return metadata["generationSettled"].bool == true && terminal ? nil : runID
    }

    /// The roleplay record's kind, read as the web app reads it: under
    /// `custom` when the message has one, else at the top of the metadata.
    /// A turn or a reply names who speaks; one that does not is ignored.
    private static func roleplayKind(in metadata: JSONValue) -> String? {
        let record = roleplayRecord(in: metadata)
        switch record["kind"].string {
        case "opening": return "opening"
        case let kind? where ["turn", "reply"].contains(kind): return record["speakerId"].string == nil ? nil : kind
        default: return nil
        }
    }

    private static func roleplayRecord(in metadata: JSONValue) -> JSONValue {
        (metadata["custom"].isNull ? metadata : metadata["custom"])["roleplay"]
    }

    /// The web app stores thinking time in seconds, one entry per reasoning
    /// block; earlier builds of this app stored milliseconds.
    private static func reasoningSeconds(in metadata: JSONValue) -> Double? {
        let perBlock = metadata["reasoningDurations"].array.compactMap(\.double)
        if !perBlock.isEmpty { return perBlock.reduce(0, +) }
        if let seconds = metadata["reasoningDuration"].double { return seconds }
        return metadata["reasoningDurationMs"].double.map { $0 / 1000 }
    }

    private static func compactJSON(_ value: JSONValue) -> String? {
        switch value {
        case .null: return nil
        case .string(let string): return string
        default:
            guard let data = try? JSONSerialization.data(
                withJSONObject: value.any, options: [.fragmentsAllowed, .sortedKeys]
            ) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
    }

    // MARK: Encoding

    /// Body for `PUT /api/chat/threads/{id}/messages/{id}`.
    var storagePayload: [String: Any] {
        var content: [[String: Any]] = []
        for part in parts {
            switch part {
            case .reasoning(let text):
                content.append(["type": "reasoning", "text": text])
            case .text(let text):
                content.append(["type": "text", "text": text])
            case .image(let source):
                content.append(["type": "image", "image": source])
            case .toolCall(let call):
                var item: [String: Any] = [
                    "type": "tool-call",
                    "toolCallId": call.id,
                    "toolName": call.name,
                    "argsText": call.arguments,
                ]
                if let data = call.arguments.data(using: .utf8),
                   let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    item["args"] = args
                } else {
                    item["args"] = [String: Any]()
                }
                if let object = call.resultObject {
                    item["result"] = object.any
                } else if let result = call.result {
                    item["result"] = result
                }
                if let provenance = call.provenance { item["provenance"] = provenance.any }
                content.append(item)
            case .file:
                break
            }
        }
        if role == .assistant { content += sources.map(\.storagePart) }

        var payload: [String: Any] = [
            "id": id,
            "threadId": threadID,
            "parentId": parentID ?? NSNull(),
            "role": role.rawValue,
            "content": content,
            "createdAt": createdAt.milliseconds,
        ]
        if !attachments.isEmpty {
            payload["attachments"] = attachments.map { attachment -> [String: Any] in
                if let raw = attachment.raw, let stored = raw.any as? [String: Any] { return stored }
                var item: [String: Any] = [
                    "id": attachment.id,
                    "type": attachment.isImage ? "image" : "document",
                    "name": attachment.name,
                    "contentType": attachment.contentType,
                    "status": ["type": "complete"],
                ]
                if let dataURL = attachment.dataURL {
                    item["content"] = [["type": "image", "image": dataURL]]
                } else if let text = attachment.text {
                    item["content"] = [["type": "text", "text": text]]
                } else {
                    item["content"] = [[String: Any]]()
                }
                if let original = attachment.original { item["original"] = original.payload }
                return item
            }
        }

        var metadata: [String: Any] = ["client": "ios"]
        if createdAtIsEstimated { metadata["createdAtEstimated"] = true }
        if let serverTimings { metadata["serverTimings"] = serverTimings.any }
        if role == .assistant, let modelStamp { metadata["modelStamp"] = modelStamp.payload }
        if let contextUsage { metadata["contextUsage"] = contextUsage.storagePayload }
        if let contextTruncation { metadata["contextTruncation"] = contextTruncation.any }
        if let compactionMarkers { metadata["compactionMarkers"] = compactionMarkers.any }
        if let stats {
            // The web app's keys: a stopped or truncated reply is `incomplete`,
            // and thinking time is in seconds, one entry per reasoning block.
            switch stats.finishReason {
            case "cancelled", "length":
                metadata["incomplete"] = ["reason": stats.finishReason ?? ""]
            case let reason?:
                metadata["stopReason"] = reason
            case nil:
                break
            }
            if let seconds = stats.reasoningSeconds, role == .assistant, !reasoning.isEmpty {
                let rounded = (seconds * 10).rounded() / 10
                metadata["reasoningDuration"] = rounded
                let perBlock = stats.reasoningDurations.map { $0.map { $0 as Any } ?? NSNull() }
                metadata["reasoningDurations"] = perBlock.isEmpty ? [rounded] : perBlock
            }
        }
        if role == .assistant, let incompleteReason { metadata["incomplete"] = ["reason": incompleteReason] }
        payload["metadata"] = metadata
        return payload
    }
}

// MARK: - Models & runtime status

/// A model available on the server, from `GET /api/hub/local`, or one
/// trained or exported in Studio, from `GET /api/hub/unsloth-models`.
struct LocalModel: Identifiable, Equatable {
    /// Value for `model_path` in `POST /api/inference/load`.
    var loadID: String
    var displayName: String
    var format: String
    var source: String
    var sizeBytes: Int64
    var requiresVariant: Bool
    var supportsVision: Bool

    var id: String { loadID }

    /// Trained or exported in Studio.
    var isFineTuned: Bool { source == "unsloth" }

    /// A LoRA adapter, loaded on top of its base model.
    var isAdapter: Bool { format == "adapter" }

    init?(json: JSONValue) {
        guard let loadID = json["load_id"].string ?? json["id"].string else { return nil }
        let capabilities = json["capabilities"]
        guard capabilities["can_chat"].bool ?? false, !(json["partial"].bool ?? false) else { return nil }
        // Image, speech and embedding models are listed too; the phone app only chats.
        if let task = json["task"].string, !task.isEmpty,
           !["text-generation", "image-text-to-text", "any-to-any"].contains(task) {
            return nil
        }
        self.loadID = loadID
        displayName = json["display_name"].string ?? LocalModel.shortName(loadID)
        format = json["model_format"].string ?? ""
        source = json["source"].string ?? ""
        sizeBytes = Int64(json["size_bytes"].double ?? 0)
        requiresVariant = capabilities["requires_variant"].bool ?? false
        supportsVision = capabilities["supports_vision"].bool ?? false
    }

    static func shortName(_ id: String) -> String {
        let decoded = id.removingPercentEncoding ?? id
        return decoded.split(separator: "/").last.map(String.init) ?? decoded
    }

    var subtitle: String {
        var pieces: [String] = []
        switch format {
        case "gguf": pieces.append("GGUF")
        case "safetensors": pieces.append("Safetensors")
        case "adapter": pieces.append("LoRA")
        default: break
        }
        if let parameters = parameterLabel { pieces.append(parameters) }
        switch source {
        case "ollama": pieces.append("Ollama")
        case "lmstudio": pieces.append("LM Studio")
        case "hf_cache": pieces.append("Hugging Face")
        default: break
        }
        if sizeBytes > 50_000_000 {
            pieces.append(ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file))
        }
        if supportsVision { pieces.append("Vision") }
        // What the web app's model details read from the name (`detectCapabilities`).
        if Self.matches(displayName, #"audio|whisper|speech|tts|stt|asr|parler|sesame|bark|wav2vec|hubert|musicgen|speecht5|vocos|encodec|clap|ultravox|kyutai|moshi"#) {
            pieces.append("Audio")
        }
        if Self.matches(displayName, #"think|reason|qwq|deepseek[-_]?r|gpt[-_]?oss|(?:^|[-_/])o1(?:[-_]|$)|nemotron[-_]reasoning"#) {
            pieces.append("Reasoning")
        }
        if Self.matches(displayName, #"tool[-_]use|function[-_]call"#) { pieces.append("Tool use") }
        return pieces.joined(separator: " · ")
    }

    /// The parameter count the name carries, as the web app's chip shows it:
    /// "Qwen3-30B-A3B" is "30B".
    private var parameterLabel: String? {
        let name = Self.shortName(displayName)
        guard let match = name.range(of: #"(?:^|[-_])\d+(?:\.\d+)?[Bb](?:[-_]|$)"#, options: .regularExpression) else {
            return nil
        }
        let digits = name[match].trimmingCharacters(in: CharacterSet(charactersIn: "-_bB"))
        return digits.isEmpty ? nil : digits + "B"
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

struct GGUFVariant: Identifiable, Equatable {
    var quant: String
    var sizeBytes: Int64
    var id: String { quant }
}

struct InferenceStatus: Equatable {
    var activeModel: String?
    /// The load id the active model was loaded from.
    var modelIdentifier: String?
    var servingCheckpoints: [String]
    var displayName: String?
    var ggufVariant: String?
    var loading: [String]
    var loaded: [String]
    /// Every model kept in memory, the one this status describes first.
    var servingModels: [LoadedModel]
    /// Full Studio's "Keep multiple models loaded": "off", "fit" or
    /// "always". Nil from a server that does not report it.
    var multiModelMode: String?
    var isVision: Bool
    /// Whether the model takes audio clips (`has_audio_input`).
    var hasAudioInput: Bool
    /// Whether the model reads video (`has_video_input`).
    var hasVideoInput: Bool
    var isGGUF: Bool
    var isMLX: Bool
    var isNPU: Bool
    /// "auto" unless a managed engine (vLLM, SGLang and so on) serves the model.
    var engine: String
    /// The loaded model's recommended sampling values (`top_p`, `top_k`, ...).
    var recommendedSampling: JSONValue
    var contextLength: Int?
    var supportsReasoning: Bool
    var reasoningStyle: String
    var reasoningEffortLevels: [String]
    var reasoningEffortDefault: String?
    var reasoningAlwaysOn: Bool
    /// The template can keep earlier replies' thinking (`preserve_thinking`).
    var supportsPreserveThinking: Bool
    var preserveThinkingDefault: Bool
    var supportsTools: Bool

    init(json: JSONValue) {
        activeModel = json["active_model"].string
        modelIdentifier = json["model_identifier"].string
        servingCheckpoints = json["serving_checkpoints"].stringArray
        displayName = json["display_name"].string
        ggufVariant = json["gguf_variant"].string
        loading = json["loading"].stringArray
        loaded = json["loaded"].stringArray
        multiModelMode = json["multi_model_mode"].string
        isVision = json["is_vision"].bool ?? false
        hasAudioInput = json["has_audio_input"].bool ?? false
        hasVideoInput = json["has_video_input"].bool ?? false
        isGGUF = json["is_gguf"].bool ?? false
        isMLX = json["is_mlx"].bool ?? false
        isNPU = json["is_npu"].bool ?? false
        engine = json["engine"].string ?? "auto"
        recommendedSampling = json["inference"]
        contextLength = json["context_length"].int
        supportsReasoning = json["supports_reasoning"].bool ?? false
        reasoningStyle = json["reasoning_style"].string ?? "enable_thinking"
        reasoningEffortLevels = json["reasoning_effort_levels"].stringArray
        reasoningEffortDefault = json["reasoning_effort_default"].string
        reasoningAlwaysOn = json["reasoning_always_on"].bool ?? false
        supportsPreserveThinking = json["supports_preserve_thinking"].bool ?? false
        preserveThinkingDefault = json["preserve_thinking_default"].bool ?? false
        supportsTools = json["supports_tools"].bool ?? false
        servingModels = LoadedModel.list(in: json, activeModel: activeModel, activeQuant: ggufVariant)
    }

    /// Model name without the size/quant suffix some sources append.
    var shortTitle: String { Self.trimSuffix(title) }

    static func trimSuffix(_ name: String) -> String {
        guard name.hasSuffix(")"), let open = name.lastIndex(of: "("), open > name.startIndex else {
            return name
        }
        let trimmed = name[..<open].trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? name : trimmed
    }

    var hasModel: Bool { !(activeModel ?? "").isEmpty }

    func isServing(_ model: LocalModel) -> Bool {
        hasModel && (modelIdentifier == model.loadID || servingCheckpoints.contains(model.loadID))
    }

    var title: String {
        if let displayName, !displayName.isEmpty { return displayName }
        if let activeModel, !activeModel.isEmpty { return LocalModel.shortName(activeModel) }
        return "Select model"
    }
}

struct ModelLoadProgress: Equatable {
    var loadID: String
    var displayName: String
    /// Sent as `load_request_id`, so a cancel stops this attempt only.
    var requestID = UUID().uuidString.lowercased()
    var phase: String?
    var fraction: Double?
    /// Cancel was tapped and the server is stopping the load.
    var isCancelling = false
    /// Bytes downloaded or read so far, while the server reports them.
    var bytesLoaded: Double?
    var bytesTotal: Double?
    private var samples: [(time: TimeInterval, bytes: Double)] = []

    init(loadID: String, displayName: String) {
        self.loadID = loadID
        self.displayName = displayName
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.loadID == rhs.loadID && lhs.displayName == rhs.displayName && lhs.requestID == rhs.requestID
            && lhs.phase == rhs.phase && lhs.fraction == rhs.fraction && lhs.isCancelling == rhs.isCancelling
            && lhs.bytesLoaded == rhs.bytesLoaded && lhs.bytesTotal == rhs.bytesTotal
    }

    /// Takes one reading of `/api/inference/load-progress`.
    mutating func record(phase: String?, loaded: Double?, total: Double?, at time: TimeInterval) {
        // Each phase counts its own bytes (download, then reading into memory).
        if phase != self.phase { samples = [] }
        self.phase = phase
        guard let loaded, let total, total > 0 else {
            bytesLoaded = nil
            bytesTotal = nil
            samples = []
            return
        }
        if total != bytesTotal || loaded < (samples.last?.bytes ?? 0) { samples = [] }
        bytesLoaded = loaded
        bytesTotal = total
        samples.append((time, loaded))
        // The last 15 seconds price the rate, as in the web app.
        while samples.count > 2, time - samples[0].time > 15 { samples.removeFirst() }
    }

    /// Bytes per second over the recent readings, once there are enough of
    /// them and the bytes are still moving.
    private var rate: Double? {
        guard samples.count >= 3, let first = samples.first, let last = samples.last,
              last.time - first.time >= 3, last.bytes > first.bytes else { return nil }
        // Stalled: no new bytes in the last 15 seconds.
        guard let moved = samples.lastIndex(where: { $0.bytes < last.bytes }),
              last.time - samples[moved + 1].time <= 15 else { return nil }
        return (last.bytes - first.bytes) / (last.time - first.time)
    }

    /// "3.2 of 8.4 GB · 45.1 MB/s · 2m 3s left", in the web app's units.
    var transferDetail: String? {
        guard let bytesLoaded, let bytesTotal else { return nil }
        var pieces = [String(format: "%.1f of %.1f GB", bytesLoaded / 1e9, bytesTotal / 1e9)]
        if let rate {
            pieces.append(Self.formatRate(rate))
            if bytesLoaded < bytesTotal { pieces.append("\(Self.formatETA((bytesTotal - bytesLoaded) / rate)) left") }
        }
        return pieces.joined(separator: " · ")
    }

    private static func formatRate(_ rate: Double) -> String {
        let kib = 1024.0
        if rate < kib { return String(format: "%.0f B/s", rate) }
        if rate < kib * kib { return String(format: "%.1f KB/s", rate / kib) }
        if rate < kib * kib * kib { return String(format: "%.1f MB/s", rate / (kib * kib)) }
        return String(format: "%.2f GB/s", rate / (kib * kib * kib))
    }

    private static func formatETA(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s >= 86_400 { return "> 24h" }
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 > 0 ? "\(s / 60)m \(s % 60)s" : "\(s / 60)m" }
        let minutes = (s % 3600) / 60
        return minutes > 0 ? "\(s / 3600)h \(minutes)m" : "\(s / 3600)h"
    }
}

// MARK: - Pending attachments (composer)

struct PendingImage: Identifiable, Equatable, @unchecked Sendable {
    let id = UUID().uuidString.lowercased()
    /// A small copy for the composer chip; the full image lives only in `dataURL`.
    var image: UIImage
    var dataURL: String
    var name = "photo.jpg"

    /// Downscales and JPEG-encodes a picked photo so the request body stays small.
    init?(image: UIImage, maxDimension: CGFloat = 1568) {
        let largest = max(image.size.width, image.size.height)
        let scale = largest > maxDimension ? maxDimension / largest : 1
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = resized.jpegData(compressionQuality: 0.82) else { return nil }
        let side: CGFloat = 192
        let thumbScale = min(1, side / max(size.width, size.height, 1))
        self.image = resized.preparingThumbnail(
            of: CGSize(width: size.width * thumbScale, height: size.height * thumbScale)
        ) ?? resized
        self.dataURL = "data:image/jpeg;base64," + data.base64EncodedString()
    }

    var attachment: MessageAttachment {
        MessageAttachment(id: id, name: name, contentType: "image/jpeg", dataURL: dataURL)
    }
}

// MARK: - Helpers

extension Date {
    init?(milliseconds: Double?) {
        guard let milliseconds, milliseconds > 0 else { return nil }
        // Tolerate second-resolution timestamps.
        let seconds = milliseconds > 100_000_000_000 ? milliseconds / 1000 : milliseconds
        self.init(timeIntervalSince1970: seconds)
    }

    var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}
