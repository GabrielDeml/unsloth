// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import LlamaKit
import os

/// Downloaded GGUF models (`LlamaCatalog`), run with llama.cpp through
/// LlamaKit. Each reply reads the whole chat again: Qwen3.5 is a hybrid
/// model, so nothing of an earlier prompt can be reused. At most one model
/// is in memory, and it is let go when the app leaves the foreground, on a
/// memory warning, and when another model is chosen.
enum LlamaOnDeviceEngine {
    static let contextTokens = 8192

    private struct Stops {
        var inBackground = false
        var memoryWarning = false
        /// The path of the chosen model, `nil` for another kind of model,
        /// and whether any was chosen since launch.
        var wanted: String?
        var hasChosen = false
    }

    /// Read by a running reply between tokens, from the runner's queue.
    private static let stops = OSAllocatedUnfairLock(initialState: Stops())

    static func llamaFile(_ model: LlamaModel, at url: URL) -> LlamaFile {
        LlamaFile(path: url.path(percentEncoded: false), contextTokens: contextTokens, requiredBytes: model.memoryNeeded)
    }

    // MARK: Answering

    @MainActor static func events(
        _ request: OnDeviceRequest, model: LlamaModel, file url: URL
    ) -> AsyncThrowingStream<ServerSentEvent, Error> {
        let name = model.name
        let deviceName = request.deviceName
        let file = llamaFile(model, at: url)
        // Continue writes on in the reply it resumes, which has no thinking open.
        let resumes = request.continues && request.question.isEmpty
        // Whether the reply has an answer begun, which is what Continue needs.
        let answerBegun = OSAllocatedUnfairLock(initialState: resumes)
        return OnDeviceChunks.stream(describing: { error in
            message(for: error, name: name, deviceName: deviceName, canContinue: answerBegun.withLock { $0 })
        }) { continuation in
            defer { unloadIfUnwanted(file.path) }
            let busy = stops.withLock { flags -> Bool in
                // A warning before this reply has been dealt with by unloading.
                flags.memoryWarning = false
                return flags.inBackground
            }
            if busy { throw OnDeviceFailure("\(name) can't answer while the app is in the background.") }
            let runner = LlamaRunner.shared
            if await runner.loadedPath != file.path {
                continuation.yield(OnDeviceChunks.progress(phase: "loading"))
            }
            let window = try await runner.load(file)
            guard !request.question.isEmpty || request.continues else {
                throw OnDeviceFailure("There is no question for \(name) to answer.")
            }
            let thinking = request.thinking ?? false
            let fit = try await OnDeviceContext.fit(
                request, window: window, reserve: min(request.maxTokens ?? 2048, window / 2), modelName: name
            ) { instructions, history, question in
                try checkStops()
                return try await runner.count(
                    segments(instructions, history, question, thinking: thinking, openLast: false), in: file
                )
            }
            if fit.dropped > 0 {
                continuation.yield(OnDeviceChunks.truncated(
                    dropped: fit.dropped, before: fit.tokensBefore, after: fit.promptTokens, window: window
                ))
            }

            let prompt = segments(request.instructions, fit.history, request.question, thinking: thinking, openLast: resumes)
            let relay = Relay(
                continuation: continuation, split: ThinkingSplit(startsInReasoning: thinking && !resumes),
                answerBegun: answerBegun
            )
            let cap = max(1, min(request.maxTokens ?? .max, window - fit.promptTokens))
            try checkStops()
            let result: LlamaResult
            do {
                result = try await runner.generate(
                    prompt, in: file, sampling: sampling(request, model: model, thinking: thinking), maxTokens: cap,
                    shouldStop: { stops.withLock { $0.inBackground || $0.memoryWarning } },
                    onEvent: { relay.handle($0) }
                )
            } catch {
                // A stopped reply keeps the text held back at the end, as Continue starts from it.
                relay.flush()
                throw error
            }
            relay.flush()
            continuation.yield(OnDeviceChunks.finish(result.hitLimit ? "length" : "stop"))
            continuation.yield(OnDeviceChunks.usage(
                prompt: result.promptTokens, completion: result.completionTokens,
                decoded: Double(result.completionTokens), decodeMS: result.decodeMS
            ))
        }
    }

    /// Stops a reply before a runner call would load the model again in the background.
    private static func checkStops() throws {
        if stops.withLock({ $0.inBackground || $0.memoryWarning }) { throw LlamaError.stopped }
    }

    /// Turns the runner's events into chunks. Called only from the runner's
    /// queue, one event at a time.
    private final class Relay: @unchecked Sendable {
        let continuation: AsyncThrowingStream<ServerSentEvent, Error>.Continuation
        var split: ThinkingSplit
        let answerBegun: OSAllocatedUnfairLock<Bool>

        init(
            continuation: AsyncThrowingStream<ServerSentEvent, Error>.Continuation, split: ThinkingSplit,
            answerBegun: OSAllocatedUnfairLock<Bool>
        ) {
            self.continuation = continuation
            self.split = split
            self.answerBegun = answerBegun
        }

        func handle(_ event: LlamaEvent) {
            switch event {
            case .prefill(let processed, let total):
                // A short prompt is read too fast for a percentage to help.
                guard total > 512 else { return }
                continuation.yield(OnDeviceChunks.progress(phase: "prefill", ["processed": processed, "total": total]))
            case .text(let text):
                send(split.feed(text))
            case .speed(let rate):
                continuation.yield(OnDeviceChunks.progress(phase: "decode", ["tok_per_s": rate]))
            }
        }

        func flush() {
            send(split.flush())
        }

        private func send(_ pieces: (reasoning: String, content: String)) {
            if !pieces.reasoning.isEmpty { continuation.yield(OnDeviceChunks.reasoning(pieces.reasoning)) }
            if !pieces.content.isEmpty {
                continuation.yield(OnDeviceChunks.content(pieces.content))
                if pieces.content.contains(where: { !$0.isWhitespace }) { answerBegun.withLock { $0 = true } }
            }
        }
    }

    // MARK: Prompt

    /// The chat in ChatML, as Qwen3.5's template writes it. Only the markers
    /// are read as control tokens, so typed text can never act as one. The
    /// question ends with the assistant's turn opened, its thinking opened
    /// or already closed; `openLast` leaves the last reply open to write on.
    static func segments(
        _ instructions: String, _ history: [OnDeviceRequest.Turn], _ question: String, thinking: Bool, openLast: Bool
    ) -> [LlamaSegment] {
        let noThinking = "<think>\n\n</think>\n\n"
        var segments: [LlamaSegment] = []
        func turn(_ role: String, _ text: String, closed: Bool = true) {
            segments.append(LlamaSegment("<|im_start|>", special: true))
            segments.append(LlamaSegment(role + "\n"))
            if !text.isEmpty { segments.append(LlamaSegment(text)) }
            if closed {
                segments.append(LlamaSegment("<|im_end|>", special: true))
                segments.append(LlamaSegment("\n"))
            }
        }
        if !instructions.isEmpty { turn("system", instructions) }
        for (index, item) in history.enumerated() {
            if openLast, index == history.count - 1, !item.isUser {
                turn("assistant", noThinking + item.text, closed: false)
            } else {
                turn(item.isUser ? "user" : "assistant", item.text)
            }
        }
        if !question.isEmpty {
            turn("user", question)
            turn("assistant", thinking ? "<think>\n" : noThinking, closed: false)
        }
        return segments
    }

    // MARK: Sampling

    /// What the request sets, else Qwen's values for thinking on or off, as
    /// the web app and the server use them.
    static func sampling(_ request: OnDeviceRequest, model: LlamaModel, thinking: Bool) -> LlamaSampling {
        let qwen = ChatStore.qwenThinkingSampling(model: model.repo, thinking: thinking, variant: model.quant) ?? [:]
        return LlamaSampling(
            temperature: max(0, request.temperature ?? qwen[.temperature] ?? 0.7),
            topP: min(max(request.topP ?? qwen[.topP] ?? 1, 0), 1),
            topK: max(0, request.topK ?? qwen[.topK].map { Int($0) } ?? 0),
            minP: min(max(request.minP ?? qwen[.minP] ?? 0, 0), 1),
            repetitionPenalty: request.repetitionPenalty ?? 1,
            presencePenalty: request.presencePenalty ?? qwen[.presencePenalty] ?? 0,
            seed: request.seed
        )
    }

    // MARK: Memory

    /// Loads a model as it is chosen, so the first reply starts sooner.
    static func prepare(_ model: LlamaModel, file url: URL) {
        let file = llamaFile(model, at: url)
        Task.detached(priority: .userInitiated) {
            guard !stops.withLock({ $0.inBackground }) else { return }
            _ = try? await LlamaRunner.shared.load(file)
        }
    }

    static func unload() {
        Task.detached { await LlamaRunner.shared.unload() }
    }

    /// Unloads any model other than the one `id` names, the model chosen
    /// from now on.
    static func unload(unless id: String?) {
        let keep = id.flatMap(LlamaCatalog.model(id:)).map { OnDeviceLibrary.fileURL($0).path(percentEncoded: false) }
        stops.withLock {
            $0.wanted = keep
            $0.hasChosen = true
        }
        Task.detached {
            let runner = LlamaRunner.shared
            if let loaded = await runner.loadedPath, loaded != keep { await runner.unload() }
        }
    }

    /// A reply or title still being written as another model was chosen loads
    /// its own again, so it is let go once that ends.
    private static func unloadIfUnwanted(_ path: String) {
        guard stops.withLock({ $0.hasChosen && $0.wanted != path }) else { return }
        Task.detached {
            let runner = LlamaRunner.shared
            if await runner.loadedPath == path { await runner.unload() }
        }
    }

    /// Unloads the model at `url` if it is the one in memory.
    static func unload(file url: URL) async {
        let runner = LlamaRunner.shared
        if await runner.loadedPath == url.path(percentEncoded: false) { await runner.unload() }
    }

    /// iOS stops the GPU's work in the background, so a reply stops there
    /// and the model is let go.
    static func setInBackground(_ on: Bool) {
        stops.withLock { $0.inBackground = on }
        if on { unload() }
    }

    static func memoryWarning() {
        stops.withLock { $0.memoryWarning = true }
        unload()
    }

    // MARK: Errors

    static func message(for error: Error, name: String, deviceName: String, canContinue: Bool) -> String {
        switch error as? LlamaError {
        case .stopped?:
            let flags = stops.withLock { $0 }
            let next = canContinue ? "Continue to finish the reply." : "Try again."
            return flags.memoryWarning && !flags.inBackground
                ? "Stopped because this \(deviceName) ran low on memory. \(next)"
                : "Paused when you left the app. \(next)"
        case .notEnoughMemory?:
            return "There isn't enough free memory for \(name) right now. Close other apps and try again, or choose a smaller model."
        case .loadFailed?:
            return "\(name) couldn't be loaded. Delete it and download it again."
        case .unavailable?:
            return "This build can't run downloaded models."
        default:
            return "\(name) couldn't answer. Try again."
        }
    }
}

/// Splits a reply written after `<think>\n` into its thinking and its
/// answer at `</think>`. Tag text never reaches either, even when a tag
/// arrives in pieces.
struct ThinkingSplit {
    private static let open = "<think>"
    private static let close = "</think>"

    private(set) var inReasoning: Bool
    /// Text that may be the start of a tag, kept until the next piece says.
    private var held = ""
    /// Nothing has been written yet, so a repeated `<think>` can still come.
    private var atStart: Bool
    /// The newlines after `</think>` are dropped.
    private var trimsNewlines = false

    init(startsInReasoning: Bool) {
        inReasoning = startsInReasoning
        atStart = startsInReasoning
    }

    mutating func feed(_ piece: String) -> (reasoning: String, content: String) {
        var text = held + piece
        held = ""
        var reasoning = ""
        if inReasoning {
            if atStart {
                if text.count < Self.open.count, Self.open.hasPrefix(text) {
                    held = text
                    return ("", "")
                }
                if text.hasPrefix(Self.open) { text.removeFirst(Self.open.count) }
                atStart = false
            }
            if let range = text.range(of: Self.close) {
                reasoning = String(text[..<range.lowerBound])
                text = String(text[range.upperBound...])
                inReasoning = false
                trimsNewlines = true
            } else {
                let kept = Self.partialClose(at: text)
                held = String(text.suffix(kept))
                return (String(text.dropLast(kept)), "")
            }
        }
        if trimsNewlines {
            text = String(text.drop(while: \.isNewline))
            if !text.isEmpty { trimsNewlines = false }
        }
        return (reasoning, text)
    }

    /// What was held back, once the reply has ended.
    mutating func flush() -> (reasoning: String, content: String) {
        defer { held = "" }
        return inReasoning ? (held, "") : ("", held)
    }

    /// The length of the longest end of `text` that could begin `</think>`.
    private static func partialClose(at text: String) -> Int {
        for length in stride(from: min(close.count - 1, text.count), through: 1, by: -1)
        where close.hasPrefix(text.suffix(length)) {
            return length
        }
        return 0
    }
}
