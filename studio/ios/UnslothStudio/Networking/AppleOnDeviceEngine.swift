// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model (FoundationModels, iOS 26 and later). Every use
/// of the framework is behind an availability check, so on iOS 17 to 25
/// the model is simply not offered. Each reply starts a fresh session from
/// the request's turns.
enum AppleOnDeviceEngine {
    enum Availability: Equatable {
        case available, requiresNewerOS, deviceNotEligible, appleIntelligenceNotEnabled, modelNotReady, unknown
    }

    static var availability: Availability {
        #if DEBUG
        if let forced = debugOverride { return forced.availability }
        #endif
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else { return .requiresNewerOS }
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return .deviceNotEligible
            case .appleIntelligenceNotEnabled: return .appleIntelligenceNotEnabled
            case .modelNotReady: return .modelNotReady
            @unknown default: return .unknown
            }
        }
        #else
        return .requiresNewerOS
        #endif
    }

    /// Listed in the model list: iOS 26 on a device that can run Apple
    /// Intelligence, whether or not it is ready.
    static var isOffered: Bool {
        let availability = availability
        return availability != .requiresNewerOS && availability != .deviceNotEligible
    }

    /// The window in tokens, the reply included.
    static var contextSize: Int? {
        #if DEBUG
        if let forced = debugOverride { return forced == .echo ? 4096 : systemContextSize ?? 4096 }
        #endif
        return systemContextSize
    }

    private static var systemContextSize: Int? {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else { return nil }
        return SystemLanguageModel.default.contextSize
        #else
        return nil
        #endif
    }

    /// Why the model cannot answer now, in words for the chat.
    static func unavailableText(_ availability: Availability, deviceName: String) -> String? {
        switch availability {
        case .available:
            return nil
        case .appleIntelligenceNotEnabled:
            return "Apple Intelligence is turned off. Turn it on in Settings, or choose another model."
        case .modelNotReady:
            return "Apple Intelligence is still getting ready on this \(deviceName). Try again later, or choose another model."
        case .unknown:
            return "Apple Intelligence isn't available right now. Check Settings › Apple Intelligence & Siri, or choose another model."
        case .requiresNewerOS, .deviceNotEligible:
            return "This device can't run Apple Intelligence. Choose another model."
        }
    }

    static let noQuestion = "There is no question for Apple Intelligence to answer."

    /// The token estimate where the system cannot count (before iOS 26.4):
    /// a third of a token per ASCII character and one per other character,
    /// as Apple describes English and Chinese, Japanese and Korean, plus a
    /// few per turn.
    static func estimate(_ texts: [String]) -> Int {
        texts.filter { !$0.isEmpty }.reduce(0) { total, text in
            var ascii = 0, other = 0
            for scalar in text.unicodeScalars {
                if scalar.isASCII { ascii += 1 } else { other += 1 }
            }
            return total + ascii / 3 + other + 4
        }
    }

    static func events(_ request: OnDeviceRequest) -> AsyncThrowingStream<ServerSentEvent, Error> {
        OnDeviceChunks.stream(describing: { message(for: $0, deviceName: request.deviceName) }) { continuation in
            // `availability` is a debug build's forced state where one is set.
            let unavailable = unavailableText(availability, deviceName: request.deviceName)
                ?? unavailableText(.requiresNewerOS, deviceName: request.deviceName) ?? ""
            #if canImport(FoundationModels)
            guard #available(iOS 26.0, *) else { throw OnDeviceFailure(unavailable) }
            try await generate(request, into: continuation)
            #else
            throw OnDeviceFailure(unavailable)
            #endif
        }
    }

    /// The framework's errors in words for the chat: iOS 27's error types
    /// and iOS 26's `GenerationError`, which an older system still throws.
    static func message(for error: Error, deviceName: String) -> String {
        let busy = "Apple Intelligence is busy. Wait a moment and try again."
        let answering = "Apple Intelligence is already answering. Wait for it to finish."
        let tooLong = "This chat is too long for Apple Intelligence. Start a new chat or choose another model."
        let blocked = "Apple's safety filter blocked this message or its reply."
        let declined = "Apple Intelligence declined to answer this."
        let language = "Apple Intelligence doesn't support this language yet."
        let failed = "Apple Intelligence couldn't answer. Try again."
        let unavailable = unavailableText(availability, deviceName: deviceName)
            ?? unavailableText(.unknown, deviceName: deviceName) ?? failed
        #if canImport(FoundationModels)
        if #available(iOS 27.0, *) {
            if let error = error as? LanguageModelError {
                switch error {
                case .contextSizeExceeded: return tooLong
                case .rateLimited: return busy
                case .guardrailViolation: return blocked
                case .refusal: return declined
                case .unsupportedLanguageOrLocale: return language
                case .timeout: return "Apple Intelligence took too long to answer. Try again."
                default: return failed
                }
            }
            if error is SystemLanguageModel.Error { return unavailable }
            if error is LanguageModelSession.Error { return answering }
        }
        if #available(iOS 26.0, *), let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: return tooLong
            case .assetsUnavailable: return unavailable
            case .guardrailViolation: return blocked
            case .unsupportedLanguageOrLocale: return language
            case .rateLimited: return busy
            case .concurrentRequests: return answering
            case .refusal: return declined
            default: return failed
            }
        }
        #endif
        return failed
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
extension AppleOnDeviceEngine {
    private static func generate(
        _ request: OnDeviceRequest, into continuation: AsyncThrowingStream<ServerSentEvent, Error>.Continuation
    ) async throws {
        if let problem = unavailableText(availability, deviceName: request.deviceName) {
            throw OnDeviceFailure(problem)
        }
        guard !request.question.isEmpty else { throw OnDeviceFailure(noQuestion) }
        let model = SystemLanguageModel.default
        let window = model.contextSize
        var exact = true
        let fit = try await OnDeviceContext.fit(
            request, window: window, reserve: min(request.maxTokens ?? 1024, window / 2),
            modelName: OnDeviceModels.appleName
        ) { instructions, history, question in
            let counted = await count(instructions, history, question)
            exact = exact && counted.exact
            return counted.tokens
        }
        if fit.dropped > 0 {
            continuation.yield(OnDeviceChunks.truncated(
                dropped: fit.dropped, before: exact ? fit.tokensBefore : nil, after: exact ? fit.promptTokens : nil,
                window: window
            ))
        }

        var options = GenerationOptions()
        if let temperature = request.temperature { options.temperature = min(max(temperature, 0), 1) }
        if let topP = request.topP, topP > 0, topP < 1 { options.samplingMode = .random(probabilityThreshold: topP) }
        let cap = max(1, min(request.maxTokens ?? .max, window - fit.promptTokens))
        options.maximumResponseTokens = cap

        let session = LanguageModelSession(
            model: model, tools: [], transcript: transcript(request.instructions, fit.history)
        )
        // Snapshots hold the whole reply so far; each chunk carries what is new.
        var sent = ""
        var sentScalars = 0
        var firstToken: Date?
        var firstScalars = 0
        var usage: (prompt: Int, completion: Int)?
        for try await snapshot in session.streamResponse(to: request.question, options: options) {
            try Task.checkCancellation()
            if #available(iOS 27.0, *) {
                usage = (snapshot.usage.input.totalTokenCount, snapshot.usage.output.totalTokenCount)
            }
            let text: String = snapshot.content
            let scalars = text.unicodeScalars
            guard scalars.count > sentScalars else { continue }
            #if DEBUG
            if !scalars.starts(with: sent.unicodeScalars) {
                print("Apple Intelligence rewrote text it had already streamed; the shown reply may differ.")
            }
            #endif
            let delta = String(String.UnicodeScalarView(scalars.dropFirst(sentScalars)))
            sent = text
            sentScalars = scalars.count
            if firstToken == nil { firstToken = Date(); firstScalars = sentScalars }
            continuation.yield(OnDeviceChunks.content(delta))
        }
        // A reply of a few words arrives in a burst or two, too few to time.
        let decodeMS = firstToken.map { Date().timeIntervalSince($0) * 1000 }.flatMap { $0 >= 250 ? $0 : nil }

        // Counts only where the system gives them: exact from iOS 27,
        // counted from iOS 26.4.
        if usage == nil, #available(iOS 26.4, *), exact, let completion = try? await model.tokenCount(for: sent) {
            usage = (fit.promptTokens, completion)
        }
        // Where nothing counts the reply, the estimate tells whether it ran into the cap.
        let produced = usage?.completion ?? estimate([sent])
        continuation.yield(OnDeviceChunks.finish(produced >= cap ? "length" : "stop"))
        if let usage {
            // The first snapshot's text came before the clock started.
            let decoded = Double(usage.completion) * Double(sentScalars - firstScalars) / Double(max(sentScalars, 1))
            continuation.yield(OnDeviceChunks.usage(
                prompt: usage.prompt, completion: usage.completion, decoded: decoded, decodeMS: decodeMS
            ))
        }
    }

    /// Tokens of the instructions, turns and question together, counted by
    /// the system from iOS 26.4 (`exact`), estimated before.
    private static func count(
        _ instructions: String, _ history: [OnDeviceRequest.Turn], _ question: String
    ) async -> (tokens: Int, exact: Bool) {
        if #available(iOS 26.4, *) {
            var turns = history
            if !question.isEmpty { turns.append(OnDeviceRequest.Turn(isUser: true, text: question, start: 0)) }
            if let tokens = try? await SystemLanguageModel.default.tokenCount(for: transcript(instructions, turns)) {
                return (tokens, true)
            }
        }
        return (estimate([instructions, question] + history.map(\.text)), false)
    }

    private static func transcript(_ instructions: String, _ turns: [OnDeviceRequest.Turn]) -> Transcript {
        var entries: [Transcript.Entry] = []
        if !instructions.isEmpty {
            entries.append(.instructions(Transcript.Instructions(
                segments: [.text(Transcript.TextSegment(content: instructions))], toolDefinitions: []
            )))
        }
        for turn in turns {
            let segments: [Transcript.Segment] = [.text(Transcript.TextSegment(content: turn.text))]
            entries.append(turn.isUser
                ? .prompt(Transcript.Prompt(segments: segments))
                : .response(Transcript.Response(assetIDs: [], segments: segments)))
        }
        return Transcript(entries: entries)
    }
}
#endif

#if DEBUG
extension AppleOnDeviceEngine {
    /// Debug builds only, on any iOS version: the launch argument
    /// `-debug.onDeviceAvailability <value>` forces a state. "echo" offers
    /// the model with a 4096-token window and answers with
    /// `EchoOnDeviceEngine`; "notEligible" hides it.
    enum DebugOverride: String {
        case echo, notEnabled, notReady, notEligible, unknown

        var availability: Availability {
            switch self {
            case .echo: return .available
            case .notEnabled: return .appleIntelligenceNotEnabled
            case .notReady: return .modelNotReady
            case .notEligible: return .deviceNotEligible
            case .unknown: return .unknown
            }
        }
    }

    static var debugOverride: DebugOverride? {
        UserDefaults.standard.string(forKey: "debug.onDeviceAvailability").flatMap(DebugOverride.init(rawValue:))
    }
}
#endif
