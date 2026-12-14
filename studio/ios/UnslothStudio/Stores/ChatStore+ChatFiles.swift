// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Files a chat keeps on the server beside its messages, handled as the web
/// app does: the documents its retrieval searches, the folder its tools
/// work in, and replies saved to its project's sources.
extension ChatStore {
    // MARK: This chat's documents

    /// What "This chat's documents" searches (`GET /api/rag/threads/{id}/documents`),
    /// failed files included. The rows have a project source's shape.
    func threadDocuments(_ threadID: String) async throws -> [ProjectSource] {
        let json = try await api.send("GET", "/api/rag/threads/\(Self.pathComponent(threadID))/documents", timeout: 20)
        return json["documents"].array.compactMap(ProjectSource.init(json:))
    }

    /// Adds a picked file to the chat's documents, as the web app's upload does.
    func addThreadDocument(_ url: URL, to threadID: String) async throws -> String? {
        try await addSource(url, at: "/api/rag/threads/\(Self.pathComponent(threadID))/documents")
    }

    // MARK: Chat folder

    /// The folders a chat's files are in: the one its tools use now and,
    /// for a chat moved into a project, its own earlier one, as the web app
    /// lists them.
    func chatFolderSessions(of threadID: String) -> [String] {
        let current = sandboxSessionID(for: threadID)
        return current == threadID ? [current] : [current, threadID]
    }

    /// What is in a chat folder (`GET /api/inference/sandbox/{session}`).
    /// Empty when there is no folder yet or the server cannot list one.
    func chatFolderFiles(session: String) async -> [SandboxFile] {
        let route = Self.chatFolderRoute(session, then: nil)
        guard let json = try? await api.send("GET", route.path, query: route.query, timeout: 20) else { return [] }
        return json["files"].array.compactMap { entry in
            guard let name = entry["name"].string, !name.isEmpty else { return nil }
            let size = entry["size"].double.flatMap { $0 >= 0 && $0 < 1e15 ? Int64($0) : nil }
            return SandboxFile(session: session, path: name, size: size)
        }
    }

    enum FolderUpload {
        case added(String)
        /// A file of that name is already there.
        case taken
    }

    /// Puts a picked file in the folder the chat's tools work in
    /// (`POST /api/inference/sandbox/{session}/upload`), without adding it
    /// to the conversation. A name already there is refused unless
    /// `overwrite`, so a file a tool wrote is never replaced unasked.
    func uploadToChatFolder(_ url: URL, threadID: String, overwrite: Bool) async throws -> FolderUpload {
        let session = sandboxSessionID(for: threadID)
        let form = FileUploadForm(fileName: url.lastPathComponent, contentType: "application/octet-stream")
        var body = try await Self.readSource(url, form: form, limit: AttachmentLimits.documentBytes)
        // The server's `overwrite` field defaults to false. Added after the
        // file, so a large body is extended rather than copied.
        if overwrite {
            body.removeLast(form.tail.count)
            body.append(Data("\r\n--\(form.boundary)\r\nContent-Disposition: form-data; name=\"overwrite\"\r\n\r\ntrue".utf8))
            body.append(form.tail)
        }
        let route = Self.chatFolderRoute(session, then: "upload")
        do {
            let json = try await api.send(
                "POST", route.path, query: route.query, body: body,
                contentType: "multipart/form-data; boundary=\(form.boundary)", timeout: 600
            )
            return .added(json["name"].string ?? url.lastPathComponent)
        } catch APIError.server(409, _) where !overwrite {
            return .taken
        }
    }

    /// The folder's route, or a route under it, with the same rule for
    /// session ids as its files' routes.
    private static func chatFolderRoute(_ session: String, then segment: String?) -> (path: String, query: [URLQueryItem]) {
        let route = ToolEnvelope.sandboxRoute(session: session, file: segment ?? "_")
        return (segment == nil ? String(route.path.dropLast(2)) : route.path, route.query)
    }

    // MARK: Project sources

    /// Saves a reply to its project's sources as a Markdown file, as the
    /// web app's "Save to project sources" does: its thinking, tool calls
    /// and sources included, named after the chat. Says so in the banner,
    /// and again if the file then fails to index.
    func saveReplyToProjectSources(_ message: ChatMessage) async {
        let session = self.session
        guard let projectID = projectID(ofThread: message.threadID) else {
            showNotice("This chat isn't in a project.")
            return
        }
        let markdown = ReplySourceMarkdown.render(message)
        guard !markdown.allSatisfy(\.isWhitespace) else {
            showNotice("No content to save.")
            return
        }
        let title = threads.first { $0.id == message.threadID }?.title ?? ""
        let fileName = ReplySourceMarkdown.fileName(title.isEmpty ? "reply" : "\(title) - reply")
        let form = FileUploadForm(fileName: fileName, contentType: "text/markdown")
        var body = form.head
        body.append(Data(markdown.utf8))
        body.append(form.tail)
        let json: JSONValue
        do {
            json = try await api.send(
                "POST", "/api/rag/projects/\(Self.pathComponent(projectID))/documents", body: body,
                contentType: "multipart/form-data; boundary=\(form.boundary)", timeout: 120
            )
        } catch {
            guard session == self.session else { return }
            report(error, prefix: "Couldn't save to project sources. ")
            return
        }
        guard session == self.session else { return }
        // The next reply in the project searches its sources without waiting for a read.
        settingsWrites.instructions.projects[projectID, default: ProjectContext()].hasSources = true
        projectSourcesReads += 1
        showNotice("Saved to project sources.")
        if let job = json["jobId"].string {
            await watchIngestion(job, fileName: json["filename"].string ?? fileName, session: session)
        }
    }

    /// Follows the file's indexing job, as the web app does, so a file that
    /// fails to index does not just never appear among the sources.
    private func watchIngestion(_ jobID: String, fileName: String, session: UUID) async {
        for _ in 0..<150 {
            try? await Task.sleep(for: .seconds(2))
            guard session == self.session,
                  let job = try? await api.send("GET", "/api/rag/jobs/\(Self.pathComponent(jobID))", timeout: 20)
            else { return }
            switch job["status"].string {
            case "failed":
                guard session == self.session else { return }
                banner = "Couldn't index \(fileName). \(job["error"].string ?? "Indexing failed")"
                return
            case "completed", "cancelled":
                return
            default:
                continue
            }
        }
    }

    private func showNotice(_ text: String) {
        noticeText = text
        banner = text
    }
}

/// A reply as a project source, in the web app's Markdown for one
/// (`replySourceMarkdown`): text, thinking in a closed section, each tool
/// call with its arguments and result, and the reply's sources.
enum ReplySourceMarkdown {
    static func render(_ message: ChatMessage) -> String {
        var blocks: [String] = []
        for part in message.parts {
            switch part {
            case .text(let text):
                let text = AudioPlayerTag.removing(from: text, placeholder: "[generated audio omitted]")
                if !text.allSatisfy(\.isWhitespace) { blocks.append(text) }
            case .reasoning(let text):
                guard !text.allSatisfy(\.isWhitespace) else { continue }
                // A quoted details tag would close this section early.
                let text = text.replacingOccurrences(
                    of: #"<(/?)(details)((?:\s[^>]*)?)>"#, with: "&lt;$1$2$3>", options: [.regularExpression, .caseInsensitive]
                )
                blocks.append("<details>\n<summary>thinking</summary>\n\n\(text)\n\n</details>")
            case .toolCall(let call):
                blocks.append(toolCall(call))
            case .image:
                blocks.append(label("[image attachment]"))
            case .file:
                continue
            }
        }
        for source in message.storedSources {
            let web = ["http", "https"].contains(source.url.scheme?.lowercased() ?? "")
            blocks.append(web
                ? "**source:** [\(label(source.title))](<\(source.url.absoluteString)>)"
                : "**source:** \(inlineCode(source.title))")
        }
        // Saved picture tokens would point the model at pictures that are not there.
        return ToolEnvelope.removingImageTokens(from: blocks.joined(separator: "\n\n"))
    }

    private static func toolCall(_ call: ToolCall) -> String {
        var parts = ["**tool call:** \(inlineCode(ToolEnvelope.mcpTitle(toolName: call.name, provenance: call.provenance) ?? call.name))"]
        let arguments = Data(call.arguments.utf8)
        if let object = (try? JSONSerialization.jsonObject(with: arguments)) as? [String: Any] {
            for key in object.keys.sorted() {
                parts.append(value(key, object[key] as Any))
            }
        } else if !call.arguments.allSatisfy(\.isWhitespace) {
            parts.append(value("args", call.arguments))
        }
        if let result = call.result {
            parts.append(value("result", result))
        }
        return parts.joined(separator: "\n\n")
    }

    private static func value(_ key: String, _ value: Any) -> String {
        if let text = value as? String {
            return text.contains(where: \.isNewline) ? "**\(label(key)):**\n\n\(fence(text))" : "**\(label(key)):** \(inlineCode(text))"
        }
        if value is [Any] || value is [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            return "**\(label(key)):**\n\n\(fence(String(decoding: data, as: UTF8.self), language: "json"))"
        }
        let text: String
        switch value {
        case is NSNull: text = "null"
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): text = number.boolValue ? "true" : "false"
        case let number as NSNumber: text = number.stringValue
        default: text = "\(value)"
        }
        return "**\(label(key)):** \(inlineCode(text))"
    }

    private static func longestRun(of character: Character, in text: String) -> Int {
        var longest = 0, run = 0
        for each in text {
            run = each == character ? run + 1 : 0
            longest = max(longest, run)
        }
        return longest
    }

    private static func fence(_ body: String, language: String = "") -> String {
        let ticks = String(repeating: "`", count: max(3, longestRun(of: "`", in: body) + 1))
        return "\(ticks)\(language)\n\(body)\n\(ticks)"
    }

    private static func inlineCode(_ raw: String) -> String {
        let value = raw.replacingOccurrences(of: #"[\r\n]+"#, with: " ", options: .regularExpression)
        let ticks = String(repeating: "`", count: longestRun(of: "`", in: value) + 1)
        let padded = value.hasPrefix(" ") && value.hasSuffix(" ") && !value.allSatisfy { $0 == " " }
        let pad = value.isEmpty || value.hasPrefix("`") || value.hasSuffix("`") || padded ? " " : ""
        return "\(ticks)\(pad)\(value)\(pad)\(ticks)"
    }

    /// A label or link title, escaped so it stays plain text.
    private static func label(_ value: String) -> String {
        value.replacingOccurrences(of: #"[\r\n]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"([\\\[\]*`<])"#, with: #"\\$1"#, options: .regularExpression)
    }

    // MARK: File name

    /// The web app's name for a saved source (`projectSourceFileName`): the
    /// title made safe as a file name, at most 180 bytes, with ".md".
    static func fileName(_ title: String) -> String {
        var cleaned = String(String.UnicodeScalarView(title.unicodeScalars.map { scalar in
            if scalar.value < 0x20 || scalar.value == 0x7f { return " " }
            return "\\/:*?\"<>|".unicodeScalars.contains(scalar) ? "_" : scalar
        }))
        cleaned = cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var stem = ""
        var used = 0
        for character in cleaned {
            used += String(character).utf8.count
            if used > 180 { break }
            stem.append(character)
        }
        stem = stem.replacingOccurrences(of: #"[\s.]+$"#, with: "", options: .regularExpression)
        guard stem.range(of: "[A-Za-z0-9]", options: .regularExpression) != nil else { return "chat.md" }
        let head = stem.prefix { $0 != "." }
        if String(head).range(of: "^(?:con|prn|aux|nul|com[1-9¹²³]|lpt[1-9¹²³])$", options: [.regularExpression, .caseInsensitive]) != nil {
            return "\(head)_\(stem.dropFirst(head.count)).md"
        }
        return "\(stem).md"
    }
}
