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

extension ChatMessage {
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
