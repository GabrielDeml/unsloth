// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import LlamaKit
import UIKit

/// Models that answer on this device instead of on the Studio server. One
/// is chosen as a `CloudModel` whose provider type is `on_device` and whose
/// provider id names the engine, so the rules for a connection's model (no
/// Studio tools, no server status) apply to it. Its requests are built as
/// for any model and answered here, in the server's stream format; chats
/// and replies are still saved on the server.
enum OnDeviceModels {
    static let providerType = "on_device"
    static let idPrefix = "device::"
    /// Part of the id saved on chats: renaming it would stop them restoring it.
    static let appleName = "Apple Intelligence"
    static let appleEngine = "apple"
    static let appleID = id(engine: appleEngine, model: appleName)
    /// GGUF models downloaded to this device and run with llama.cpp.
    static let llamaEngine = "llama"

    /// `device::<engine>::<encodeURIComponent(model)>`, shaped like a
    /// connection's `external::` id.
    static func id(engine: String, model: String) -> String {
        "\(idPrefix)\(engine)::\(CloudModel.encodeURIComponent(model))"
    }

    /// Whether a built request goes to a model on this device.
    static func answers(_ payload: [String: Any]) -> Bool {
        payload["provider_type"] as? String == providerType
    }

    // MARK: This device

    @MainActor static var deviceName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    /// The model list's section header.
    @MainActor static var place: String { "On this \(deviceName)" }

    /// The provider saved on each reply, read on every device.
    @MainActor static var providerName: String { "On \(deviceName)" }

    // MARK: Models

    /// Apple's model, when this system and device offer it.
    @MainActor static var apple: CloudModel? {
        guard AppleOnDeviceEngine.isOffered else { return nil }
        return CloudModel(
            providerID: appleEngine, providerType: providerType, providerName: providerName, modelID: appleName,
            supportsVision: false, supportsStudioTools: false, contextWindow: AppleOnDeviceEngine.contextSize
        )
    }

    /// A downloaded GGUF model. It thinks or not as the chat chooses.
    @MainActor static func llama(_ model: LlamaModel) -> CloudModel {
        CloudModel(
            providerID: llamaEngine, providerType: providerType, providerName: providerName, modelID: model.modelID,
            supportsVision: false, supportsStudioTools: false, reasoning: .onOff(canTurnOff: true),
            contextWindow: LlamaOnDeviceEngine.contextTokens
        )
    }

    /// The model an id names, when this device offers it. A downloaded
    /// model too big for this device is still offered, so a chat that has
    /// it says why it cannot answer.
    @MainActor static func model(id: String) -> CloudModel? {
        if id == appleID { return apple }
        guard Llama.isAvailable, let model = LlamaCatalog.model(id: id),
              OnDeviceLibrary.shared.isDownloaded(model) else { return nil }
        return llama(model)
    }

    /// The model an id names, when it can answer now.
    @MainActor static func availableModel(id: String) -> CloudModel? {
        if id == appleID {
            guard AppleOnDeviceEngine.availability == .available else { return nil }
            return apple
        }
        guard let model = LlamaCatalog.model(id: id), OnDeviceLibrary.shared.fits(model) else { return nil }
        return self.model(id: id)
    }

    /// The selection kept from the last launch: a connection's model as it
    /// was, a model on this device afresh while the device still offers it.
    @MainActor static func current(_ restored: CloudModel) -> CloudModel? {
        restored.isOnDevice ? model(id: restored.id) : restored
    }

    // MARK: Availability

    /// Why the model list's row cannot be chosen, under its name.
    @MainActor static func availabilityNote(_ availability: AppleOnDeviceEngine.Availability) -> String? {
        switch availability {
        case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in Settings to use it."
        case .modelNotReady: return "Still downloading to this \(deviceName). Try again later."
        case .unknown: return "Not available right now."
        case .available, .requiresNewerOS, .deviceNotEligible: return nil
        }
    }

    /// Why the chosen model cannot answer now, if it is one on this device.
    @MainActor static func problem(for model: CloudModel?) -> String? {
        guard let model, model.isOnDevice else { return nil }
        switch model.providerID {
        case appleEngine:
            return AppleOnDeviceEngine.unavailableText(AppleOnDeviceEngine.availability, deviceName: deviceName)
        case llamaEngine:
            guard Llama.isAvailable else { return "This build can't run downloaded models." }
            let library = OnDeviceLibrary.shared
            guard let entry = LlamaCatalog.model(id: model.id), library.isDownloaded(entry) else {
                return "\(model.title) isn't downloaded on this \(deviceName). Download it in the model list, or choose another model."
            }
            guard library.fits(entry) else {
                return "\(entry.name) needs more memory than this \(deviceName) has. Choose a smaller model."
            }
            return nil
        default:
            return nil
        }
    }

    // MARK: Answering

    /// The reply to a built request, as the server would stream it, from
    /// the engine its `provider_id` names.
    @MainActor static func events(payload: [String: Any]) -> AsyncThrowingStream<ServerSentEvent, Error> {
        let request = OnDeviceRequest(payload: payload, deviceName: deviceName)
        switch request.engine {
        case appleEngine:
            #if DEBUG
            if AppleOnDeviceEngine.debugOverride == .echo { return EchoOnDeviceEngine.events(request) }
            #endif
            return AppleOnDeviceEngine.events(request)
        case llamaEngine:
            if let model = LlamaCatalog.model(id: id(engine: llamaEngine, model: request.model)),
               OnDeviceLibrary.shared.isDownloaded(model) {
                return LlamaOnDeviceEngine.events(request, model: model, file: OnDeviceLibrary.fileURL(model))
            }
            fallthrough
        default:
            return AsyncThrowingStream { $0.finish(throwing: OnDeviceFailure("This model isn't on this device.")) }
        }
    }
}

/// A reply a model on this device could not write, in words for the chat.
struct OnDeviceFailure: LocalizedError {
    var text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

/// What a model on this device reads from a `/v1/chat/completions` request:
/// the system text, the earlier turns, the question, sampling and whether
/// to think. Pictures, audio, video, tool calls and earlier thinking are
/// left out.
struct OnDeviceRequest: Sendable {
    struct Turn: Sendable {
        var isUser: Bool
        var text: String
        /// Where the turn starts among the request's non-system messages,
        /// which is how many are left out when the context starts here.
        var start: Int
    }

    var engine: String
    var model: String
    var instructions: String
    var history: [Turn]
    /// Empty when the request does not end with a question.
    var question: String
    var questionStart: Int
    var maxTokens: Int?
    var temperature: Double?
    var topP: Double?
    var topK: Int?
    var minP: Double?
    var repetitionPenalty: Double?
    var presencePenalty: Double?
    var seed: UInt32?
    /// `thinking.type`, else `reasoning_effort` ("none" is off); `nil` when neither is sent.
    var thinking: Bool?
    /// Older turns are left out of a chat too long for the model, unless
    /// the account's Auto-compact is off.
    var dropsOldTurns: Bool
    /// Continue: the last earlier turn is the reply being continued.
    var continues: Bool
    var deviceName: String

    init(payload: [String: Any], deviceName: String) {
        engine = payload["provider_id"] as? String ?? ""
        model = payload["external_model"] as? String ?? ""
        var system: [String] = []
        var turns: [Turn] = []
        var position = 0
        var lastTail = ""
        for message in payload["messages"] as? [[String: Any]] ?? [] {
            let role = message["role"] as? String
            let full = Self.text(of: message["content"])
            let text = full.trimmingCharacters(in: .whitespacesAndNewlines)
            if role == "system" {
                if !text.isEmpty { system.append(text) }
                continue
            }
            defer { position += 1 }
            guard role == "user" || role == "assistant", !text.isEmpty else { continue }
            lastTail = String(full.reversed().prefix(while: \.isWhitespace).reversed())
            let isUser = role == "user"
            if let last = turns.last, last.isUser == isUser {
                turns[turns.count - 1].text += "\n\n" + text
            } else {
                turns.append(Turn(isUser: isUser, text: text, start: position))
            }
        }
        instructions = system.joined(separator: "\n\n")
        if let last = turns.last, last.isUser {
            question = last.text
            questionStart = last.start
            turns.removeLast()
        } else {
            question = ""
            questionStart = position
        }
        history = turns
        maxTokens = (payload["max_tokens"] as? NSNumber).map(\.intValue).flatMap { $0 > 0 ? $0 : nil }
        temperature = (payload["temperature"] as? NSNumber)?.doubleValue
        topP = (payload["top_p"] as? NSNumber)?.doubleValue
        topK = (payload["top_k"] as? NSNumber)?.intValue
        minP = (payload["min_p"] as? NSNumber)?.doubleValue
        repetitionPenalty = (payload["repetition_penalty"] as? NSNumber)?.doubleValue
        presencePenalty = (payload["presence_penalty"] as? NSNumber)?.doubleValue
        seed = (payload["seed"] as? NSNumber).flatMap { UInt32(exactly: $0.int64Value) }
        if let type = (payload["thinking"] as? [String: Any])?["type"] as? String {
            thinking = type == "enabled"
        } else if let effort = payload["reasoning_effort"] as? String {
            thinking = effort != "none"
        } else {
            thinking = nil
        }
        dropsOldTurns = payload["context_overflow"] as? String != "error"
        continues = payload["continue_final_message"] as? Bool == true && history.last?.isUser == false
        // llama.cpp writes on from the reply's last character, so a line break
        // it ended with stays; without it the model would write it again.
        if continues, engine == OnDeviceModels.llamaEngine { history[history.count - 1].text += lastTail }
        self.deviceName = deviceName
    }

    /// A message's text: a string, or its text parts.
    private static func text(of content: Any?) -> String {
        if let string = content as? String { return string }
        let parts = (content as? [[String: Any]] ?? []).compactMap { part in
            part["type"] as? String == "text" ? part["text"] as? String : nil
        }
        return parts.joined(separator: "\n")
    }
}

/// The chunks a model on this device streams, shaped as the server's so
/// the reply is read, shown and saved as any other.
enum OnDeviceChunks {
    static let done = ServerSentEvent(data: "[DONE]")

    static func content(_ delta: String) -> ServerSentEvent {
        event(["choices": [["index": 0, "delta": ["content": delta]]]])
    }

    static func reasoning(_ delta: String) -> ServerSentEvent {
        event(["choices": [["index": 0, "delta": ["reasoning_content": delta]]]])
    }

    /// The server's progress frame: "loading", "prefill" with `processed`
    /// and `total`, or "decode" with `tok_per_s`.
    static func progress(phase: String, _ fields: [String: Any] = [:]) -> ServerSentEvent {
        event(fields.merging(["type": "generation_progress", "phase": phase]) { _, new in new })
    }

    static func finish(_ reason: String) -> ServerSentEvent {
        event(["choices": [["index": 0, "delta": [String: Any](), "finish_reason": reason]]])
    }

    /// Token counts, with llama.cpp-style timings so the speed shows.
    /// `decoded` of the reply's tokens were written in `decodeMS`.
    static func usage(prompt: Int, completion: Int, decoded: Double, decodeMS: Double?) -> ServerSentEvent {
        var chunk: [String: Any] = [
            "choices": [Any](),
            "usage": ["prompt_tokens": prompt, "completion_tokens": completion, "total_tokens": prompt + completion],
        ]
        if let decodeMS, decodeMS > 0, completion > 0, decoded > 0 {
            chunk["timings"] = [
                "prompt_n": prompt, "predicted_n": completion, "predicted_ms": decodeMS,
                "predicted_per_second": decoded / (decodeMS / 1000),
            ]
        }
        return event(chunk)
    }

    /// The server's report that older turns were left out (`context_window.py`),
    /// with the prompt's tokens only where they were counted, not estimated.
    static func truncated(dropped: Int, before: Int?, after: Int?, window: Int) -> ServerSentEvent {
        var frame: [String: Any] = [
            "type": "context_truncated", "fits": true, "dropped_messages": dropped, "context_length": window,
        ]
        if let before, let after {
            frame["prompt_tokens_before"] = before
            frame["prompt_tokens_after"] = after
        }
        return event(frame)
    }

    private static func event(_ object: [String: Any]) -> ServerSentEvent {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return ServerSentEvent(data: String(decoding: data, as: UTF8.self))
    }

    /// Runs `produce` in its own task and streams what it yields, then
    /// `[DONE]`. Ending the stream (Stop) cancels the task; any other
    /// error ends it in the engine's words.
    static func stream(
        describing describe: @escaping @Sendable (Error) -> String,
        _ produce: @escaping @Sendable (AsyncThrowingStream<ServerSentEvent, Error>.Continuation) async throws -> Void
    ) -> AsyncThrowingStream<ServerSentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await produce(continuation)
                    continuation.yield(done)
                    continuation.finish()
                } catch let failure as OnDeviceFailure {
                    continuation.finish(throwing: failure)
                } catch {
                    let stopped = error is CancellationError || Task.isCancelled
                    continuation.finish(throwing: stopped ? CancellationError() : OnDeviceFailure(describe(error)))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Fits a request into a model's context window.
enum OnDeviceContext {
    struct Fit {
        var history: [OnDeviceRequest.Turn]
        var promptTokens: Int
        /// Non-system messages of the request left out.
        var dropped: Int
        var tokensBefore: Int
    }

    /// Keeps the newest turns that fit with room for `reserve` tokens of
    /// reply; the kept history starts with a question. `count` gives the
    /// tokens of instructions, turns and question together.
    static func fit(
        _ request: OnDeviceRequest, window: Int, reserve: Int, modelName: String,
        count: (String, [OnDeviceRequest.Turn], String) async throws -> Int
    ) async throws -> Fit {
        let budget = window - reserve
        let full = try await count(request.instructions, request.history, request.question)
        if full <= budget { return Fit(history: request.history, promptTokens: full, dropped: 0, tokensBefore: full) }
        // Continue keeps the reply it continues and that reply's question:
        // without them there is nothing to continue.
        let tail = request.continues ? Array(request.history.suffix(2)) : []
        let tooLong = OnDeviceFailure(request.continues
            ? "This reply is too long for \(modelName) to continue. Choose another model to continue it."
            : "This message and the chat's instructions are too long for \(modelName). Shorten them, or choose another model."
        )
        let fixed = try await count(request.instructions, tail, request.question)
        // A question alone that does not fit is too long whatever the setting.
        guard fixed <= budget else { throw tooLong }
        guard request.dropsOldTurns || request.history.count == tail.count else {
            throw OnDeviceFailure("This chat is too long for \(modelName). Start a new chat or choose another model.")
        }
        let history = Array(request.history.dropLast(tail.count))
        var room = budget - fixed
        var start = history.count
        while start > 0 {
            let cost = try await count("", [history[start - 1]], "")
            guard cost <= room else { break }
            room -= cost
            start -= 1
        }
        while start < history.count, !history[start].isUser { start += 1 }
        var kept = Array(history[start...])
        // Turns counted apart can come to more than together; check the whole.
        var tokens = try await count(request.instructions, kept + tail, request.question)
        while tokens > budget, !kept.isEmpty {
            kept.removeFirst()
            while let first = kept.first, !first.isUser { kept.removeFirst() }
            tokens = try await count(request.instructions, kept + tail, request.question)
        }
        guard tokens <= budget else { throw tooLong }
        kept += tail
        let dropped = kept.first?.start ?? request.questionStart
        return Fit(history: kept, promptTokens: tokens, dropped: dropped, tokensBefore: full)
    }
}

#if DEBUG
/// Debug builds only: answers for Apple Intelligence when
/// `debug.onDeviceAvailability` is "echo", by streaming the question back
/// word by word through the shared fitting and chunks, so the whole path
/// can be tried where Apple's model cannot run.
enum EchoOnDeviceEngine {
    static func events(_ request: OnDeviceRequest) -> AsyncThrowingStream<ServerSentEvent, Error> {
        OnDeviceChunks.stream(describing: { _ in "Apple Intelligence couldn't answer. Try again." }) { continuation in
            guard !request.question.isEmpty else { throw OnDeviceFailure(AppleOnDeviceEngine.noQuestion) }
            let window = 4096
            let fit = try await OnDeviceContext.fit(
                request, window: window, reserve: min(request.maxTokens ?? 1024, window / 2),
                modelName: OnDeviceModels.appleName
            ) { instructions, history, question in
                AppleOnDeviceEngine.estimate([instructions, question] + history.map(\.text))
            }
            if fit.dropped > 0 {
                continuation.yield(OnDeviceChunks.truncated(dropped: fit.dropped, before: nil, after: nil, window: window))
            }
            let cap = max(1, min(request.maxTokens ?? .max, window - fit.promptTokens))
            let words = request.question.components(separatedBy: " ")
            let started = Date()
            for (index, word) in words.prefix(cap).enumerated() {
                try await Task.sleep(nanoseconds: 40_000_000)
                continuation.yield(OnDeviceChunks.content(index == 0 ? word : " " + word))
            }
            let written = min(words.count, cap)
            continuation.yield(OnDeviceChunks.finish(words.count > cap ? "length" : "stop"))
            continuation.yield(OnDeviceChunks.usage(
                prompt: fit.promptTokens, completion: written, decoded: Double(written),
                decodeMS: Date().timeIntervalSince(started) * 1000
            ))
        }
    }
}
#endif
