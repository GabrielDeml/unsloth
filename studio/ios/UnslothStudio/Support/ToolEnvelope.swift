// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Reads the envelopes the server appends to a tool's result text (created
/// files, images, MCP output) and stores the result in the shape the web app
/// saves, so a chat reads the same on the phone and in the browser.
enum ToolEnvelope {
    /// Tools that run code in the chat's sandbox.
    static let sandboxRunTools: Set<String> = ["python", "terminal"]
    /// Tools whose result can list the files they created.
    static let sandboxFileTools: Set<String> = ["python", "terminal", "edit_file", "generate_image", "generate_video"]
    /// Tools whose result can name images they wrote into the sandbox.
    static let imageSentinelTools: Set<String> = ["python", "terminal", "code_execution", "generate_image"]

    private static let filesMarker = "\n__FILES__:"
    private static let imagesMarker = "\n__IMAGES__:"
    private static let mcpImagesMarker = "\n__MCP_IMAGES__:"
    private static let mcpUIMarker = "\n__MCP_UI__:"
    private static let webImagesMarker = "\n__WEB_IMAGES__:"
    private static let ragSourcesMarker = "\n__RAG_SOURCES__:"
    /// Tools whose result ends in a source map for the card.
    static let sourceMapTools: Set<String> = ["search_knowledge_base"]

    /// Splits a finished call's raw result into the text to show and the
    /// value to store: the raw text, or the web app's structured result.
    /// `sessionID` is the sandbox the call ran in.
    static func parse(toolName: String, raw: String, sessionID: String) -> (text: String, stored: JSONValue) {
        var files: [JSONValue] = []
        var withUI = raw
        if sandboxFileTools.contains(toolName) {
            (withUI, files) = extractCreatedFiles(raw)
        }
        let (rawResult, ui) = extractMCPUI(withUI, toolName: toolName)
        var searchText = rawResult
        var webImages: [JSONValue] = []
        if toolName == "web_search" {
            (searchText, webImages) = extractSearchImages(rawResult)
        }
        let imageMarker = imageSentinelTools.contains(toolName) ? lastRange(of: imagesMarker, in: rawResult) : nil
        let mcpImages = splitMCPImages(rawResult)

        var stored: JSONValue
        if let mcpImages {
            stored = .object(["text": .string(mcpImages.text), "images": .array(mcpImages.images)])
        } else if let imageMarker,
                  let names = parseJSON(String(rawResult[imageMarker.upperBound...])),
                  case .array(let list) = names, list.allSatisfy({ $0.string != nil }) {
            stored = .object([
                "text": .string(String(rawResult[..<imageMarker.lowerBound])),
                "images": names,
                "sessionId": .string(sessionID),
                "files": .array(files),
            ])
        } else if !files.isEmpty || editedPath(toolName: toolName, text: rawResult) != nil
                    || sandboxRunTools.contains(toolName) {
            // Structured even without files: the session records where it ran.
            stored = .object([
                "text": .string(rawResult),
                "images": .array([]),
                "sessionId": .string(sessionID),
                "files": .array(files),
            ])
        } else if !webImages.isEmpty {
            stored = .object(["text": .string(searchText), "webImages": .array(webImages)])
        } else {
            stored = .string(rawResult)
        }
        if let ui {
            if mcpImages != nil, case .object(var object) = stored {
                object["ui"] = ui
                stored = .object(object)
            } else {
                stored = .object(["text": .string(stored.string ?? rawResult), "ui": ui])
            }
        }
        return (displayText(of: stored), stored)
    }

    /// The text of a stored result, plain or structured.
    static func displayText(of stored: JSONValue) -> String {
        stored.string ?? stored["text"].string ?? ""
    }

    /// The path an `edit_file` receipt names, when the result is one.
    static func editedPath(toolName: String, text: String) -> String? {
        guard toolName == "edit_file",
              let match = editReceipt.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static let editReceipt = try! NSRegularExpression(
        pattern: #"^Edited ([^\r\n]+) \([1-9]\d* replacements?\)(?:\n|$)"#
    )

    // MARK: Envelopes

    /// A document search's result without the source map the server adds
    /// for the card, and the passages that map lists. Nil when the result
    /// carries no well-formed map, as the server reads it: the last marker,
    /// followed by a JSON array. The stored result keeps the map, as the
    /// web app's does; the server drops it before the model reads it.
    static func splitKnowledgeSources(_ raw: String) -> (text: String, sources: [KnowledgeSource])? {
        guard let start = lastRange(of: ragSourcesMarker, in: raw),
              case .array(let rows)? = parseJSON(String(raw[start.upperBound...])) else { return nil }
        let text = String(String(raw[..<start.lowerBound]).reversed().drop(while: \.isWhitespace).reversed())
        return (text, rows.enumerated().map { KnowledgeSource(row: $0.element, index: $0.offset) })
    }

    private static func extractCreatedFiles(_ raw: String) -> (String, [JSONValue]) {
        guard let start = lastRange(of: filesMarker, in: raw) else { return (raw, []) }
        let end = raw.range(of: "\n__", options: .literal, range: start.upperBound..<raw.endIndex)?.lowerBound ?? raw.endIndex
        guard let parsed = parseJSON(String(raw[start.upperBound..<end])),
              case .array(let entries) = parsed, entries.allSatisfy(isSandboxFile) else { return (raw, []) }
        return (String(raw[..<start.lowerBound]) + String(raw[end...]), entries)
    }

    private static func isSandboxFile(_ entry: JSONValue) -> Bool {
        guard let name = entry["name"].string, !name.isEmpty else { return false }
        switch entry["size"] {
        case .null, .number: return true
        default: return false
        }
    }

    private static func extractMCPUI(_ raw: String, toolName: String) -> (String, JSONValue?) {
        guard toolName.hasPrefix("mcp__"), let start = lastRange(of: mcpUIMarker, in: raw) else { return (raw, nil) }
        let end = raw.range(of: "\n", options: .literal, range: start.upperBound..<raw.endIndex)?.lowerBound ?? raw.endIndex
        guard let envelope = parseJSON(String(raw[start.upperBound..<end])),
              envelope["resourceUri"].string != nil else { return (raw, nil) }
        return (String(raw[..<start.lowerBound]) + String(raw[end...]), envelope)
    }

    private static func extractSearchImages(_ raw: String) -> (String, [JSONValue]) {
        guard let start = lastRange(of: webImagesMarker, in: raw) else { return (raw, []) }
        let end = raw.range(of: "\n__", options: .literal, range: start.upperBound..<raw.endIndex)?.lowerBound ?? raw.endIndex
        guard let parsed = parseJSON(String(raw[start.upperBound..<end])),
              case .array(let entries) = parsed, !entries.isEmpty,
              entries.allSatisfy(isSearchImage) else { return (raw, []) }
        let text = String(raw[..<start.lowerBound]) + String(raw[end...])
        return (String(text.reversed().drop(while: \.isWhitespace).reversed()), entries)
    }

    /// A stored web search result that carried pictures.
    static func isSearchImagesResult(_ stored: JSONValue) -> Bool {
        let images = stored["webImages"].array
        return stored["text"].string != nil && !images.isEmpty && images.allSatisfy(isSearchImage)
    }

    /// Search text without its `[[img:…]]` picture tokens (and the blank
    /// line before a token on its own line), as the web app sends it back.
    /// Tokens inside code are code, and stay.
    static func removingImageTokens(from text: String) -> String {
        guard text.contains("[[img:") else { return text }
        let code = MarkdownCode.regions(in: text)
        let result = NSMutableString(string: text)
        for match in imageToken.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed()
        where !MarkdownCode.contains(code, match.range.location) {
            result.deleteCharacters(in: match.range)
        }
        return result as String
    }

    private static let imageToken = try! NSRegularExpression(
        pattern: #"\n\n[ \t]*\[\[img:[0-9a-f]{12}\]\][ \t]*(?=\n\n|\n?$)|\[\[img:[0-9a-f]{12}\]\]"#
    )

    private static func isSearchImage(_ entry: JSONValue) -> Bool {
        guard let id = entry["id"].string, id.count == 12, id.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
              entry["title"].string != nil, entry["domain"].string != nil,
              let source = entry["source"].string?.lowercased(),
              source.hasPrefix("http://") || source.hasPrefix("https://") else { return false }
        switch entry["subject"] {
        case .null, .string: return true
        default: return false
        }
    }

    private static func splitMCPImages(_ raw: String) -> (text: String, images: [JSONValue])? {
        guard let start = lastRange(of: mcpImagesMarker, in: raw),
              let parsed = parseJSON(String(raw[start.upperBound...])),
              case .array(let images) = parsed, !images.isEmpty,
              images.allSatisfy(isImageData) else { return nil }
        return (String(raw[..<start.lowerBound]), images)
    }

    private static func isImageData(_ image: JSONValue) -> Bool {
        image["data"].string != nil && image["mimeType"].string != nil
    }

    /// The pictures of a stored `{text, images}` result (MCP output or an
    /// image tool's), or nil when the result has another shape.
    static func mcpImages(of stored: JSONValue) -> [JSONValue]? {
        let images = stored["images"].array
        guard stored["text"].string != nil, stored["sessionId"].isNull, stored["ui"].isNull,
              !images.isEmpty, images.allSatisfy(isImageData) else { return nil }
        return images
    }

    /// The pictures of a stored MCP result that also carries an app.
    static func mcpAppImages(of stored: JSONValue) -> [JSONValue] {
        stored["images"].array.filter(isImageData)
    }

    /// Pictures put back after a replayed result's text. The server hands
    /// them to a model that reads images and drops them for any other.
    static func mcpImagesEnvelope(_ images: [JSONValue]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: images.map(\.any), options: [.withoutEscapingSlashes]))
            ?? Data("[]".utf8)
        return mcpImagesMarker + String(decoding: data, as: UTF8.self)
    }

    private static func lastRange(of marker: String, in text: String) -> Range<String.Index>? {
        text.range(of: marker, options: [.backwards, .literal])
    }

    private static func parseJSON(_ text: String) -> JSONValue? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONValue(data: data)
    }

    // MARK: Sandbox files

    /// The authenticated route of a file in a chat's sandbox. Ids that are
    /// not safe in a path go in the query, as the web app sends them.
    static func sandboxRoute(session: String, file: String) -> (path: String, query: [URLQueryItem]) {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.!~*'()")
        let encoded = file.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
        let pathSafe = (1...64).contains(session.count)
            && session.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" || $0 == "_" }
        if pathSafe {
            return ("/api/inference/sandbox/\(session)/\(encoded)", [])
        }
        return ("/api/inference/sandbox/_/\(encoded)", [URLQueryItem(name: "session", value: session)])
    }

    // MARK: MCP names

    /// "server · tool" for an MCP tool, from the call's provenance or its name.
    static func mcpTitle(toolName: String, provenance: JSONValue?) -> String? {
        guard toolName.hasPrefix("mcp__") else { return nil }
        let rest = toolName.dropFirst("mcp__".count)
        guard let separator = rest.range(of: "__"), separator.lowerBound > rest.startIndex else { return nil }
        let server = provenance?["mcp_server"].string.flatMap { $0.isEmpty ? nil : $0 }
            ?? String(rest[..<separator.lowerBound])
        let tool = provenance?["mcp_tool"].string.flatMap { $0.isEmpty ? nil : $0 }
            ?? String(rest[separator.upperBound...])
        return "\(server) · \(tool)"
    }
}

// MARK: - Sources

/// A web page a reply drew on, saved as the web app's `source` part.
struct SourceLink: Equatable, Identifiable {
    var id: String
    var url: URL
    var title: String
    var snippet: String?

    /// The site's name for the chip, without "www.".
    var site: String {
        let host = url.host() ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    init(id: String, url: URL, title: String, snippet: String?) {
        self.id = id
        self.url = url
        self.title = title
        self.snippet = snippet
    }

    /// Reads a stored `{type: "source", sourceType: "url"}` part.
    init?(part: JSONValue) {
        guard part["type"].string == "source", part["sourceType"].string == "url",
              let raw = part["url"].string, let url = Self.safeURL(raw) else { return nil }
        self.url = url
        id = part["id"].string ?? raw
        title = part["title"].string ?? ""
        snippet = part["metadata"]["description"].string
    }

    var storagePart: [String: Any] {
        var part: [String: Any] = [
            "type": "source",
            "sourceType": "url",
            "id": id,
            "url": url.absoluteString,
            "title": title,
        ]
        if let snippet { part["metadata"] = ["description": snippet] }
        return part
    }

    /// Search and page results: blocks split by `---`, each with `Title:`,
    /// `URL:` and an optional `Snippet:` line. Only http and https links.
    static func parse(searchResult text: String) -> [SourceLink] {
        guard !text.isEmpty else { return [] }
        var sources: [SourceLink] = []
        for block in text.components(separatedBy: "\n---\n") where !block.isEmpty {
            guard let title = firstMatch(titlePattern, in: block),
                  let rawURL = firstMatch(urlPattern, in: block),
                  let url = safeURL(rawURL) else { continue }
            let snippet = firstMatch(snippetPattern, in: block)?.trimmingCharacters(in: .whitespaces)
            sources.append(SourceLink(
                id: url.absoluteString, url: url,
                title: title.trimmingCharacters(in: .whitespaces),
                snippet: snippet?.isEmpty == false ? snippet : nil
            ))
        }
        return sources
    }

    private static let titlePattern = try! NSRegularExpression(pattern: #"Title:\s*(.+)"#)
    private static let urlPattern = try! NSRegularExpression(pattern: #"URL:\s*(.+)"#)
    private static let snippetPattern = try! NSRegularExpression(pattern: #"Snippet:\s*(.+)"#)

    private static func firstMatch(_ pattern: NSRegularExpression, in text: String) -> String? {
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// An absolute http(s) URL with a host, normalised the way a browser
    /// writes it (lower-case scheme and host, "/" for an empty path).
    static func safeURL(_ raw: String) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !value.contains(where: \.isNewline),
              var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        components.scheme = scheme
        components.host = host.lowercased()
        if components.path.isEmpty { components.path = "/" }
        return components.url
    }
}
