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
        // A provider's generated image.
        if let data = object["image_b64"].string, !data.isEmpty {
            return [.inline(data: data, mimeType: object["image_mime"].string ?? "image/png")]
        }
        if let session = object["sessionId"].string {
            return object["images"].stringArray.filter { !$0.isEmpty }.map { file in
                // Gemini's code puts its plots in the result itself.
                if file.hasPrefix("data:image/"), let comma = file.firstIndex(of: ","),
                   file[..<comma].hasSuffix(";base64") {
                    let mimeType = file.dropFirst("data:".count).prefix { $0 != ";" }
                    return .inline(data: String(file[file.index(after: comma)...]), mimeType: String(mimeType))
                }
                return .sandbox(session: session, file: file)
            }
        }
        return object["images"].array.compactMap { item in
            guard let data = item["data"].string, let mimeType = item["mimeType"].string,
                  mimeType.hasPrefix("image/") else { return nil }
            return .inline(data: data, mimeType: mimeType)
        }
    }

    /// A document search's text and passages, with the source map split
    /// off; nil for other tools and for results without a map.
    var knowledgeResult: (text: String, sources: [KnowledgeSource])? {
        guard ToolEnvelope.sourceMapTools.contains(name), let result else { return nil }
        return ToolEnvelope.splitKnowledgeSources(result)
    }

    /// The label of the server task a Python or terminal call moved to
    /// when it ran too long, or nil when the call finished in place.
    var backgroundTaskLabel: String? {
        guard ToolEnvelope.sandboxRunTools.contains(name), let result else { return nil }
        return BackgroundHandoff.label(in: result)
    }

    /// Result text that can list sources: plain results, and search
    /// results that carried pictures.
    var searchResultText: String? {
        guard let result else { return nil }
        guard let object = resultObject else { return result }
        return object["webImages"].array.isEmpty ? nil : result
    }

    /// The things a web search was asked to find pictures of, as the web app
    /// names them: the first five, joined by commas.
    var imageQueryLabel: String? {
        guard name == "web_search" else { return nil }
        let queries = argumentValues["image_queries"].array.compactMap { value -> String? in
            let text = (value.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        return queries.isEmpty ? nil : queries.prefix(5).joined(separator: ", ")
    }

    /// A web search that only looked for pictures.
    var isImageOnlySearch: Bool {
        argument("url") == nil && imageQueryLabel != nil
            && (argument("query") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The search returned pictures, so the card can say it found them.
    var foundSearchImages: Bool {
        resultObject.map(ToolEnvelope.isSearchImagesResult) ?? false
    }

    /// Whether the call shows its own output (a canvas, code, pictures or
    /// files), which the web app never folds into a group of calls.
    var holdsOwnOutput: Bool {
        if ["render_html", "python", "image_generation", "generate_image", "generate_video"].contains(name) { return true }
        if !createdFiles.isEmpty { return true }
        guard let object = resultObject, object["text"].string != nil else { return false }
        let images = object["images"].array
        return !images.isEmpty && images.allSatisfy { $0["data"].string != nil && $0["mimeType"].string != nil }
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

    /// Whether the call's pictures go back to the model with its result:
    /// the image and screenshot tools, and every MCP tool.
    fileprivate var isImageTool: Bool { Self.imageTools.contains(name) || name.hasPrefix("mcp__") }

    private var googleArguments: JSONValue? {
        let google = argumentValues["google"]
        return google.object == nil ? nil : google
    }

    private var hasNativePart: Bool { googleArguments?["native_part"].object != nil }

    var isProviderBuiltin: Bool {
        Self.providerBuiltinTools.contains(name.lowercased())
            && (argumentValues["_server_tool"] == .bool(true) || hasNativePart)
    }

    /// Adds the Gemini parts a finished call's frame carries to the ones in
    /// its arguments, where the web app keeps them, so the call goes back to
    /// Gemini as it came.
    mutating func addGoogleNativeParts(from google: JSONValue) {
        guard google["native_part"].object != nil, case .object(var values) = argumentValues else { return }
        var stored = values["google"]?.object ?? [:]
        let parts = Self.nativeParts(stored["native_part"] ?? .null) + Self.nativeParts(google["native_part"])
        stored["native_part"] = .object(["parts": .array(parts)])
        values["google"] = .object(stored)
        guard let data = try? JSONSerialization.data(
            withJSONObject: JSONValue.object(values).any, options: [.sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        arguments = String(decoding: data, as: UTF8.self)
    }

    /// A native part's list of parts; an older single part is read as one.
    private static func nativeParts(_ native: JSONValue) -> [JSONValue] {
        guard let object = native.object else { return [] }
        if case .array(let parts) = object["parts"] { return parts.filter { $0.object != nil } }
        let signature = object["thoughtSignature"]?.string ?? object["thought_signature"]?.string
        return ["executableCode", "codeExecutionResult", "inlineData"].compactMap { key in
            guard let part = object[key], part.object != nil else { return nil }
            var entry: [String: JSONValue] = [key: part]
            if key == "executableCode", let signature, !signature.isEmpty { entry["thoughtSignature"] = .string(signature) }
            return .object(entry)
        }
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
        // The server refuses an empty tool turn.
        let emptyResult = #"{"result":""}"#
        var text: String
        if let object = resultObject {
            if let wrapped = wrappedText(object) {
                text = wrapped.isEmpty ? emptyResult : wrapped
                if let images = ToolEnvelope.mcpImages(of: object), isImageTool {
                    text += ToolEnvelope.mcpImagesEnvelope(images)
                } else if name.hasPrefix("mcp__"), object["ui"]["resourceUri"].string != nil {
                    let images = ToolEnvelope.mcpAppImages(of: object)
                    if !images.isEmpty { text += ToolEnvelope.mcpImagesEnvelope(images) }
                }
            } else {
                text = Self.compactJSON(object)
            }
        } else if let result {
            text = result
        } else {
            return nil
        }
        var turn: [String: Any] = [
            "role": "tool", "content": text.isEmpty ? emptyResult : text, "tool_call_id": id,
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
    private func wrappedText(_ object: JSONValue) -> String? {
        guard let text = object["text"].string else { return nil }
        if name.hasPrefix("mcp__"), object["ui"]["resourceUri"].string != nil { return text }
        if ToolEnvelope.mcpImages(of: object) != nil,
           isImageTool || object.object.map({ Set($0.keys) }) == ["text", "images"] {
            return text
        }
        if ToolEnvelope.isSearchImagesResult(object) { return ToolEnvelope.removingImageTokens(from: text) }
        if ToolEnvelope.sandboxFileTools.contains(name), Self.isSandboxWrapper(object) { return text }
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

    /// The reply as the turns the model gets back: text, pictures, calls and
    /// their results, split where the reply moved on after a call. With
    /// `reasoning`, each turn also carries the thinking that led to it.
    /// Without `pictures` the reply's own pictures are left out.
    func replayTurns(reasoning includesReasoning: Bool, pictures includesPictures: Bool = true) -> [[String: Any]] {
        var turns: [[String: Any]] = []
        var texts: [String] = []
        var thoughts: [String] = []
        var calls: [[String: Any]] = []
        var results: [[String: Any]] = []
        var openRound: Int?
        // The reply's own pictures go back once, on its first turn.
        var images = includesPictures ? replayImageParts : []
        let endedEarly = incompleteReason.map { Self.incompleteLabels[$0] != nil } ?? false
        func flush(force: Bool = false) {
            // Image tokens and audio data are markup for showing that reply,
            // not prose for the model to read again.
            let text = ToolEnvelope.removingImageTokens(from: texts.joined(separator: "\n"))
                .replacingOccurrences(
                    of: #"data:audio/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=]+"#, with: "[audio]", options: .regularExpression
                )
            let hasContent = !text.isEmpty || !images.isEmpty
            let thought = thoughts.joined(separator: "\n")
            // Thinking that led nowhere in a reply that stopped early stays out.
            let sendsThought = includesReasoning && !thought.isEmpty && (hasContent || !calls.isEmpty || !endedEarly)
            guard force || hasContent || !calls.isEmpty || sendsThought else { return }
            var content: Any = text
            if !images.isEmpty {
                // Providers refuse a text part that is only whitespace.
                let textPart: [[String: Any]] = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? [] : [["type": "text", "text": text]]
                content = textPart + images
            }
            var turn: [String: Any] = ["role": "assistant", "content": content]
            if !calls.isEmpty {
                turn["tool_calls"] = calls
                // OpenAI wants no content on a turn that is only calls.
                if !hasContent { turn["content"] = NSNull() }
            }
            if sendsThought { turn["reasoning_content"] = thought }
            turns.append(turn)
            turns += results
            texts = []
            thoughts = []
            calls = []
            results = []
            images = []
            openRound = nil
        }
        for part in parts {
            switch part {
            case .reasoning(let value):
                // Thinking after a call starts the next turn.
                if !calls.isEmpty { flush() }
                thoughts.append(value)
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
           turns[0]["tool_calls"] == nil, turns[0]["reasoning_content"] == nil {
            turns[0]["content"] = label
        }
        return turns
    }

    /// The reply's pictures as `image_url` parts: its image parts, then the
    /// image of each attachment. Bare base64 is sent as a PNG data URL.
    private var replayImageParts: [[String: Any]] {
        let inline = parts.compactMap { part -> String? in
            if case .image(let source) = part { return source }
            return nil
        }
        return (inline + attachments.compactMap(\.dataURL)).filter { !$0.isEmpty }.map { source in
            let lower = source.lowercased()
            let url = lower.hasPrefix("data:") || lower.hasPrefix("http://") || lower.hasPrefix("https://")
                ? source : "data:image/png;base64,\(source)"
            return ["type": "image_url", "image_url": ["url": url]]
        }
    }

    /// An earlier reply with nothing for the model: it is left out of the
    /// history, with the question it answered.
    func isAbandonedReplay(_ turns: [[String: Any]]) -> Bool {
        guard role == .assistant, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              imageSources.isEmpty, attachments.isEmpty else { return false }
        // A reply that only thought is still a reply.
        let endedEarly = incompleteReason.map { Self.incompleteLabels[$0] != nil } ?? false
        if !endedEarly, !reasoning.isEmpty { return false }
        guard turns.count == 1, turns[0]["tool_calls"] == nil, turns[0]["reasoning_content"] == nil else { return false }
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

// MARK: - Pictures in replayed results

// Pictures from image tools go back with their results, bounded the way the
// web app bounds them before it uploads the history, which mirrors what the
// server keeps (studio/backend/core/inference/mcp_images.py): the newest
// eight, at most four per result and twelve million base64 characters in all.
// A model on the server that is not a GGUF gets one picture per tool turn.

extension ChatMessage {
    private static let maxReplayImages = 8
    private static let imageTrimStep = 4
    private static let maxImagesPerResult = 4
    private static let localImagesPerTurn = 1
    private static let decodeFailureAllowance = 4
    private static let maxReplayImageChars = 12_000_000
    private static let maxImageMimeChars = 256

    /// The history with each image tool result cut to the pictures the model
    /// gets back; a result left with none becomes its text. `readsImages`:
    /// the model takes pictures at all. `localMarkers`: a model on the server
    /// that is not a GGUF. `uncapped`: a GGUF chat with Auto-compact on,
    /// which keeps every picture and only the size bound applies.
    static func boundingToolImages(
        _ messages: [ChatMessage], readsImages: Bool, localMarkers: Bool, uncapped: Bool
    ) -> [ChatMessage] {
        struct Carrier {
            var message: Int
            var part: Int
            var images: [JSONValue]
        }
        // The results with pictures, grouped by the tool turn they replay in.
        var perExchange: [[Carrier]] = []
        for (m, message) in messages.enumerated() {
            let toolParts = message.parts.indices.compactMap { index -> (index: Int, call: ToolCall)? in
                guard case .toolCall(let call) = message.parts[index] else { return nil }
                return (index, call)
            }
            let exchanges = exchangeIndexes(of: toolParts.map(\.call))
            var byExchange: [Int: [Carrier]] = [:]
            for (k, item) in toolParts.enumerated() {
                guard item.call.isImageTool, let object = item.call.resultObject,
                      let images = ToolEnvelope.mcpImages(of: object) else { continue }
                byExchange[exchanges[k], default: []].append(Carrier(message: m, part: item.index, images: images))
            }
            for key in byExchange.keys.sorted() { perExchange.append(byExchange[key] ?? []) }
        }
        guard !perExchange.isEmpty else { return messages }
        let batches = localMarkers ? perExchange : perExchange.flatMap { $0.map { [$0] } }
        let plan: [[[JSONValue]]]
        if !readsImages {
            plan = batches.map { $0.map { _ in [] } }
        } else if localMarkers {
            plan = markerPlan(batches.map { $0.map(\.images) })
        } else {
            // Without markers each batch is one result, in the same order.
            var exchangeOf: [Int] = []
            for (e, exchange) in perExchange.enumerated() { exchangeOf += Array(repeating: e, count: exchange.count) }
            let results = perExchange.flatMap { $0.map(\.images) }
            plan = steppedPlan(results, exchangeOf: exchangeOf, uncapped: uncapped).map { [$0] }
        }
        var bounded = messages
        for (b, batch) in batches.enumerated() {
            for (r, carrier) in batch.enumerated() {
                let kept = plan[b][r]
                guard kept.count != carrier.images.count,
                      case .toolCall(var call) = bounded[carrier.message].parts[carrier.part],
                      let object = call.resultObject else { continue }
                if kept.isEmpty {
                    call.result = object["text"].string
                    call.resultObject = nil
                } else if case .object(var fields) = object {
                    fields["images"] = .array(kept)
                    call.resultObject = .object(fields)
                }
                bounded[carrier.message].parts[carrier.part] = .toolCall(call)
            }
        }
        return bounded
    }

    /// The tool turn each call lands in when the reply is replayed: a new
    /// round of the server's tool loop starts one, and a finished call of the
    /// server's own tools outside a round is one on its own.
    private static func exchangeIndexes(of calls: [ToolCall]) -> [Int] {
        var indexes: [Int] = []
        var exchange = 0
        var pending = 0
        var pendingRound: Int?
        for call in calls {
            let round = call.localRoundID
            if pending > 0, let pendingRound, let round, pendingRound != round {
                exchange += 1
                pending = 0
            }
            if let round { pendingRound = round }
            let ownPair = round == nil && call.isLocal && !call.isProviderBuiltin && call.hasResult
            if ownPair, pending > 0 {
                exchange += 1
                pending = 0
            }
            indexes.append(exchange)
            pending += 1
            if ownPair {
                exchange += 1
                pending = 0
            }
        }
        return indexes
    }

    /// One picture per tool turn, newest turn first, with a few spares for
    /// pictures the server may fail to decode.
    private static func markerPlan(_ batches: [[[JSONValue]]]) -> [[[JSONValue]]] {
        var budget = maxReplayImages
        var spare = decodeFailureAllowance
        var charsLeft = maxReplayImageChars
        var out = batches.map { $0.map { _ in [JSONValue]() } }
        for b in batches.indices.reversed() {
            let room = min(budget, localImagesPerTurn)
            var allowance = room + spare
            var taken = 0
            for r in batches[b].indices.reversed() {
                let images = batches[b][r]
                var keep: [JSONValue] = []
                for image in images {
                    if keep.count >= allowance { break }
                    guard let mimeType = image["mimeType"].string, mimeType.utf16.count <= maxImageMimeChars else { continue }
                    let cost = image["data"].string?.utf16.count ?? 0
                    // Smaller pictures behind one that does not fit may still fit.
                    if charsLeft - cost < 0 { continue }
                    charsLeft -= cost
                    keep.append(image)
                }
                allowance -= keep.count
                taken += keep.count
                out[b][r] = withReturned(images, keep)
            }
            let charged = min(taken, room)
            budget -= charged
            spare -= taken - charged
        }
        return out
    }

    /// The newest pictures up to the server's count, trimmed in steps of
    /// four as the server trims, each result admitting its first four and
    /// each tool turn at most eight. `exchangeOf[i]` is the tool turn of
    /// result `i`.
    private static func steppedPlan(_ results: [[JSONValue]], exchangeOf: [Int], uncapped: Bool) -> [[JSONValue]] {
        func candidates(_ images: [JSONValue]) -> [Int] {
            images.indices.filter { index in
                guard let mimeType = images[index]["mimeType"].string else { return false }
                return mimeType.utf16.count <= maxImageMimeChars && !isUndecodable(images[index])
            }
        }
        var admittedPerExchange: [Int: Int] = [:]
        for (i, images) in results.enumerated() {
            admittedPerExchange[exchangeOf[i], default: 0] += min(maxImagesPerResult, candidates(images).count)
        }
        let total = admittedPerExchange.values.reduce(0) { $0 + min(maxReplayImages, $1) }
        var budget = uncapped ? total : steppedKeep(total, limit: maxReplayImages)
        var spare = decodeFailureAllowance
        var charsLeft = maxReplayImageChars
        var admittedBefore: [Int: Int] = [:]
        var sentBefore: [Int: Int] = [:]
        var out = results.map { _ in [JSONValue]() }
        for i in results.indices.reversed() {
            let images = results[i]
            let e = exchangeOf[i]
            let usable = candidates(images)
            let capRoom = max(0, maxReplayImages - (admittedBefore[e] ?? 0))
            // The server's loop admits each result's first pictures and later
            // drops the oldest, so the last of them survive.
            let live = Array(usable.prefix(min(maxImagesPerResult, capRoom)))
            let shown = live.suffix(from: max(0, live.count - budget))
            var keep = Set<Int>()
            func take(_ index: Int) -> Bool {
                let cost = images[index]["data"].string?.utf16.count ?? 0
                if charsLeft - cost < 0 { return false }
                charsLeft -= cost
                keep.insert(index)
                return true
            }
            var sent = 0
            for index in shown {
                if take(index) { sent += 1 }
            }
            // A picture past the size bound leaves its place to a later one of the same result.
            var rest = Array(usable.dropFirst(live.count))
            while sent < shown.count, !rest.isEmpty {
                if take(rest.removeFirst()) { sent += 1 }
            }
            budget -= sent
            let before = sentBefore[e] ?? 0
            if shown.count == live.count {
                for index in rest {
                    if spare <= 0 { break }
                    if sent < maxImagesPerResult, before + sent < maxReplayImages { break }
                    if take(index) { spare -= 1 }
                }
            }
            admittedBefore[e, default: 0] += live.count
            sentBefore[e] = before + min(maxImagesPerResult, keep.count)
            out[i] = withReturned(images, images.indices.filter(keep.contains).map { images[$0] })
        }
        return out
    }

    /// The server's stepped trim: past the limit, whole steps of four go.
    private static func steppedKeep(_ count: Int, limit: Int) -> Int {
        if limit <= 0 { return 0 }
        if count <= limit { return count }
        let step = limit >= imageTrimStep ? imageTrimStep : 1
        return count - (count - limit + step - 1) / step * step
    }

    /// A picture whose first bytes plainly are not a raster image (SVG,
    /// HTML, JSON), which the server would fail to decode.
    private static func isUndecodable(_ image: JSONValue) -> Bool {
        // Decoded as a browser's atob does: whitespace skipped, padding optional.
        let padding = UInt8(ascii: "=")
        var head = Data((image["data"].string ?? "").utf8.prefix(32).filter { ![0x20, 0x09, 0x0A, 0x0C, 0x0D].contains($0) })
        switch head.count % 4 {
        case 1: return false
        case 2, 3:
            if head.contains(padding) { return false }
            head.append(contentsOf: repeatElement(padding, count: 4 - head.count % 4))
        default: break
        }
        guard let bytes = Data(base64Encoded: head) else { return false }
        let start = bytes.drop { [0x20, 0x09, 0x0A, 0x0D, 0x0B, 0x0C].contains($0) }.prefix(16)
        return ["<svg", "<?xml", "<!DOCTYPE", "<html", "{", "["].contains { start.starts(with: Data($0.utf8)) }
    }

    /// The kept pictures; when some were dropped, the first records how many
    /// the tool returned, so the server's note can say so.
    private static func withReturned(_ images: [JSONValue], _ keep: [JSONValue]) -> [JSONValue] {
        if keep.count == images.count { return images }
        guard case .object(var first) = keep.first else { return keep }
        let returned = max(images.first?["returned"].double ?? 0, Double(images.count))
        first["returned"] = .number(returned)
        return [.object(first)] + keep.dropFirst()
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

    /// Takes the provenance, image-sharing prompt and sandbox paths a frame carries.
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
        if let note = ToolCall.sandboxNote(frame["sandbox_paths"]) { call.sandboxNote = note }
        if let note = ToolCall.computerUseNote(frame["computer_use"]) { call.computerUseNote = note }
        // Only the frame that asks names the app, as in the web app: an earlier
        // start of the same call may have asked about less.
        call.computerUseApp = call.approvalID == nil ? nil : ToolCall.alwaysAllowableApp(frame["computer_use"])
    }
}
