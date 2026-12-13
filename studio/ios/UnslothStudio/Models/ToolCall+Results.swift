// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// An image a tool call produced: a file in the chat's sandbox, fetched
/// with the session's credentials, or image data carried in the result.
enum ToolImage: Hashable, Identifiable {
    case sandbox(session: String, file: String)
    case inline(data: String, mimeType: String)

    var id: String {
        switch self {
        case .sandbox(let session, let file): return "\(session)/\(file)"
        case .inline(let data, _): return "inline-\(data.count)-\(data.suffix(48))"
        }
    }

    var name: String {
        switch self {
        case .sandbox(_, let file): return (file as NSString).lastPathComponent
        case .inline(_, let mimeType): return "image." + (mimeType.split(separator: "/").last.map(String.init) ?? "png")
        }
    }
}

extension ToolCall {
    /// How a finished call ended, read from its result the way the server words it.
    enum Outcome {
        case succeeded, failed, declined
    }

    static func isEmptyArguments(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "{}"
    }

    var outcome: Outcome? {
        guard let result else { return nil }
        if result.hasPrefix("The user declined to run this tool call")
            || result.hasPrefix("This tool call was not run") {
            return .declined
        }
        if result.hasPrefix("Error:") || result.hasPrefix("Error ") { return .failed }
        if result.hasPrefix("Exit code "), !result.hasPrefix("Exit code 0:") { return .failed }
        return .succeeded
    }

    /// The parsed arguments, when they are a JSON object.
    var argumentValues: JSONValue {
        guard let data = arguments.data(using: .utf8), let json = try? JSONValue(data: data) else { return .null }
        return json
    }

    func argument(_ key: String) -> String? {
        argumentValues[key].string.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The arguments for reading: indented JSON, or the raw text while the
    /// model is still writing them.
    var formattedArguments: String {
        guard !Self.isEmptyArguments(arguments) else { return "" }
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else { return arguments }
        return String(decoding: pretty, as: UTF8.self)
    }

    /// Images the call produced, shown under its card.
    var images: [ToolImage] {
        guard let object = resultObject else { return [] }
        if let session = object["sessionId"].string {
            return object["images"].stringArray.filter { !$0.isEmpty }.map { .sandbox(session: session, file: $0) }
        }
        return object["images"].array.compactMap { item in
            guard let data = item["data"].string, let mimeType = item["mimeType"].string,
                  mimeType.hasPrefix("image/") else { return nil }
            return .inline(data: data, mimeType: mimeType)
        }
    }

    /// Result text that can list sources: plain results, and search
    /// results that carried pictures.
    var searchResultText: String? {
        guard let result else { return nil }
        guard let object = resultObject else { return result }
        return object["webImages"].array.isEmpty ? nil : result
    }
}

// MARK: - Replaying tool calls

// An earlier reply goes back to the model the way the web app sends it: its
// calls as `tool_calls` on an assistant turn, each followed by a `tool` turn
// with the result's text.

extension ToolCall {
    /// Tools a provider can run on its own side. Such a call goes back only
    /// as the provider's native part, never with a result.
    private static let providerBuiltinTools: Set<String> = ["web_search", "web_fetch", "code_execution", "image_generation"]
    /// Tools whose pictures the server reads as image output.
    private static let imageTools: Set<String> = ["view_image", "computer", "browser_screenshot"]

    private var googleArguments: JSONValue? {
        let google = argumentValues["google"]
        return google.object == nil ? nil : google
    }

    private var hasNativePart: Bool { googleArguments?["native_part"].object != nil }

    fileprivate var isProviderBuiltin: Bool {
        Self.providerBuiltinTools.contains(name.lowercased())
            && (argumentValues["_server_tool"] == .bool(true) || hasNativePart)
    }

    fileprivate var hasResult: Bool { result != nil || resultObject != nil }

    /// Run by the server's own tool loop, not by a provider or a client.
    var isLocal: Bool { provenance?["source"].string == "local" }

    /// The server's tool round the call ran in.
    fileprivate var localRoundID: Int? {
        guard isLocal, case .number(let round)? = provenance?["round_id"] else { return nil }
        return Int(exactly: round)
    }

    /// Whether the call goes back to the model: with its result, or as a
    /// provider's native part.
    var isReplayed: Bool {
        guard replayCall != nil else { return false }
        return isProviderBuiltin || hasResult
    }

    /// The call in an assistant turn's `tool_calls`, or nil when the model
    /// does not get it back.
    fileprivate var replayCall: [String: Any]? {
        if isProviderBuiltin, !hasNativePart { return nil }
        // Strict chat templates refuse arguments that are not one JSON object.
        let arguments = argumentValues.object == nil ? "{}" : arguments
        var entry: [String: Any] = [
            "id": id,
            "type": "function",
            "function": ["name": name, "arguments": arguments],
        ]
        if let googleArguments { entry["extra_content"] = ["google": googleArguments.any] }
        return entry
    }

    /// The `tool` turn with the call's result, or nil when there is none.
    fileprivate var replayResult: [String: Any]? {
        guard !isProviderBuiltin else { return nil }
        let text: String
        if let object = resultObject {
            text = Self.wrappedText(object, toolName: name) ?? Self.compactJSON(object)
        } else if let result {
            text = result
        } else {
            return nil
        }
        // The server refuses an empty tool turn.
        var turn: [String: Any] = [
            "role": "tool", "content": text.isEmpty ? #"{"result":""}"# : text, "tool_call_id": id,
        ]
        if !name.isEmpty { turn["name"] = name }
        // A note for the model the server attached to the result.
        if let suffix = provenance?["model_suffix"].string, !suffix.isEmpty {
            turn["extra_content"] = ["studio_model_suffix": suffix]
        }
        return turn
    }

    /// The text of a result stored in one of the app's or server's wrappers
    /// (sandbox output, MCP output with pictures or an app, a web search
    /// with pictures). Any other structured result goes back as its JSON.
    private static func wrappedText(_ object: JSONValue, toolName: String) -> String? {
        guard let text = object["text"].string else { return nil }
        let isMCP = toolName.hasPrefix("mcp__")
        if isMCP, object["ui"]["resourceUri"].string != nil { return text }
        let images = object["images"].array
        let isImageWrapper = object["sessionId"].isNull && object["ui"].isNull && !images.isEmpty
            && images.allSatisfy { $0["data"].string != nil && $0["mimeType"].string != nil }
        if isImageWrapper,
           isMCP || imageTools.contains(toolName) || object.object.map({ Set($0.keys) }) == ["text", "images"] {
            return text
        }
        if ToolEnvelope.isSearchImagesResult(object) { return ToolEnvelope.removingImageTokens(from: text) }
        if ToolEnvelope.sandboxFileTools.contains(toolName), isSandboxWrapper(object) { return text }
        return nil
    }

    private static func isSandboxWrapper(_ object: JSONValue) -> Bool {
        guard object["sessionId"].string != nil, case .array = object["images"] else { return false }
        switch object["files"] {
        case .null: return true
        case .array(let files): return files.allSatisfy { $0["name"].string != nil }
        default: return false
        }
    }

    private static func compactJSON(_ value: JSONValue) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: value.any, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]
        ) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension ChatMessage {
    private static let incompleteLabels = [
        "length": "Response hit the Max Tokens limit",
        "cancelled": "Response stopped",
        "interrupted": "Response interrupted",
        "context_window": "Response filled the model's context window",
        "empty": "The model returned an empty response",
        "quote_cut": "This response may have ended early",
    ]

    /// The reply as the turns the model gets back: text, calls and their
    /// results, split where the reply moved on after a call.
    var replayTurns: [[String: Any]] {
        var turns: [[String: Any]] = []
        var texts: [String] = []
        var calls: [[String: Any]] = []
        var results: [[String: Any]] = []
        var openRound: Int?
        func flush(force: Bool = false) {
            // Image tokens and audio data are markup for showing that reply,
            // not prose for the model to read again.
            let text = ToolEnvelope.removingImageTokens(from: texts.joined(separator: "\n"))
                .replacingOccurrences(
                    of: #"data:audio/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=]+"#, with: "[audio]", options: .regularExpression
                )
            guard force || !text.isEmpty || !calls.isEmpty else { return }
            var turn: [String: Any] = ["role": "assistant", "content": text]
            if !calls.isEmpty {
                turn["tool_calls"] = calls
                // OpenAI wants no content on a turn that is only calls.
                if text.isEmpty { turn["content"] = NSNull() }
            }
            turns.append(turn)
            turns += results
            texts = []
            calls = []
            results = []
            openRound = nil
        }
        for part in parts {
            switch part {
            case .reasoning:
                // Thinking after a call starts the next turn.
                if !calls.isEmpty { flush() }
            case .text(let value):
                if !calls.isEmpty { flush() }
                texts.append(value)
            case .toolCall(let call):
                // The server's skill preload card is not a call the model made.
                guard call.name != "studio_load_skill", let entry = call.replayCall else { continue }
                let result = call.replayResult
                // A call that never got a result (the reply stopped while it ran
                // or waited for an answer) is left out.
                guard result != nil || call.isProviderBuiltin else { continue }
                let callRound = call.localRoundID
                if !calls.isEmpty, let openRound, let callRound, openRound != callRound { flush() }
                if let callRound { openRound = callRound }
                // Each finished call of the server's own tools is its own exchange.
                let ownPair = callRound == nil && call.isLocal && result != nil
                if ownPair, !calls.isEmpty { flush() }
                calls.append(entry)
                if let result { results.append(result) }
                if ownPair { flush() }
            case .image, .file:
                continue
            }
        }
        flush(force: turns.isEmpty)
        // A reply stopped before it wrote anything says so, rather than
        // leaving an empty turn.
        if turns.count == 1, let label = incompleteReason.flatMap({ Self.incompleteLabels[$0] }),
           (turns[0]["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true,
           turns[0]["tool_calls"] == nil {
            turns[0]["content"] = label
        }
        return turns
    }

    /// An earlier reply with nothing for the model: it is left out of the
    /// history, with the question it answered.
    func isAbandonedReplay(_ turns: [[String: Any]]) -> Bool {
        guard role == .assistant, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              imageSources.isEmpty, attachments.isEmpty else { return false }
        // A reply that only thought is still a reply.
        let endedEarly = incompleteReason.map { Self.incompleteLabels[$0] != nil } ?? false
        if !endedEarly, !reasoning.isEmpty { return false }
        guard turns.count == 1, turns[0]["tool_calls"] == nil else { return false }
        return (turns[0]["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }

    /// Pages the reply drew on: the source parts saved with it, or else the
    /// pages its web searches and page reads returned.
    var sources: [SourceLink] {
        if !storedSources.isEmpty { return storedSources }
        return parts.flatMap { part -> [SourceLink] in
            guard case .toolCall(let call) = part, call.name == "web_search" || call.name == "web_fetch",
                  let text = call.searchResultText else { return [] }
            return SourceLink.parse(searchResult: text)
        }
    }
}

extension StreamAccumulator {
    /// A tool frame's arguments: the exact text when it is valid JSON, else
    /// the structured arguments.
    static func argumentsText(_ frame: JSONValue) -> String {
        if let text = frame["arguments_text"].string, !text.isEmpty,
           let data = text.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
            return text
        }
        let arguments = frame["arguments"].isNull ? JSONValue.object([:]) : frame["arguments"]
        guard let data = try? JSONSerialization.data(withJSONObject: arguments.any, options: [.sortedKeys, .fragmentsAllowed])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Takes the provenance and image-sharing prompt a frame carries.
    static func merge(_ frame: JSONValue, into call: inout ToolCall) {
        if case .object(let incoming) = frame["provenance"] {
            var merged = call.provenance?.object ?? [:]
            merged.merge(incoming) { _, new in new }
            call.provenance = .object(merged)
        }
        let disclosure = frame["image_disclosure"]
        if let server = disclosure["server"].string {
            let size = disclosure["size_bytes"].double.map {
                " (\(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)))"
            } ?? ""
            let tool = disclosure["tool"].string.map { " (\($0))" } ?? ""
            let destination = disclosure["destination"].string.map { " at \($0)" } ?? ""
            call.imageDisclosure = "Send your attached image\(size) to \(server)\(tool)\(destination)? The server may keep it."
        }
    }
}
