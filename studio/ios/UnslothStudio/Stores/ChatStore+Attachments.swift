// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Server calls behind the composer's attach menu: reading a document's
/// text, a YouTube transcript, and the account's saved prompts.
extension ChatStore {
    struct ExtractedText {
        var text: String
        var truncated: Bool
        var warning: String?
    }

    /// A file sent as the only part of a multipart form. The file is read
    /// straight into the body, between `head` and `tail`, so a large document
    /// is held in memory once.
    struct FileUploadForm: Sendable {
        let boundary = "unsloth-" + UUID().uuidString
        let head: Data
        let tail: Data

        init(fileName: String, contentType: String) {
            // The server only needs the extension; quotes, backslashes and
            // control characters such as line breaks would break the header.
            let safeName = String(String.UnicodeScalarView(fileName.unicodeScalars.map { scalar in
                scalar == "\"" || scalar == "\\" || CharacterSet.controlCharacters.contains(scalar) ? "_" : scalar
            }))
            head = Data((
                "--\(boundary)\r\n"
                    + "Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n"
                    + "Content-Type: \(contentType)\r\n\r\n"
            ).utf8)
            tail = Data("\r\n--\(boundary)--\r\n".utf8)
        }

        /// The file's own bytes in a body built from this form.
        func file(in body: Data) -> Data {
            body[(body.startIndex + head.count)..<(body.endIndex - tail.count)]
        }
    }

    /// Asks the server for a document's text (`POST /api/rag/extract-text`),
    /// the same endpoint the web app uses for files it cannot read itself.
    /// `body` is the file between `form.head` and `form.tail`.
    func extractText(_ body: Data, form: FileUploadForm) async throws -> ExtractedText {
        let json: JSONValue
        do {
            json = try await api.send(
                "POST", "/api/rag/extract-text", body: body,
                contentType: "multipart/form-data; boundary=\(form.boundary)", timeout: 600
            )
        } catch APIError.server(let status, let message) where message.hasPrefix("Unsupported file type") {
            // The server lists every type it knows; that list is no use on a phone.
            throw APIError.server(status: status, message: "This type of file can't be read.")
        }
        guard let text = json["text"].string else { throw APIError.invalidResponse }
        return ExtractedText(
            text: text,
            truncated: json["truncated"].bool ?? false,
            warning: json["warning"].string
        )
    }

    /// Whether a document's original file goes to the server: always for
    /// PDF and Office files, and for any document while python runs in
    /// Studio, as in the web app. Larger than the server takes, it is not
    /// sent at all.
    func keepsOriginal(name: String, bytes: Int) -> Bool {
        (AttachmentOriginal.alwaysKept(name) || pythonRunsInStudio) && bytes <= AttachmentOriginal.maxBytes(name)
    }

    /// Stores a document's original file on the server
    /// (`POST /api/chat/attachment-originals`) so python can open it.
    /// Quiet: a server without the endpoint, or any failure, leaves the
    /// document as its text alone.
    func uploadOriginal(_ body: Data, form: FileUploadForm) async -> AttachmentOriginal? {
        let session = self.session
        guard let json = try? await api.send(
            "POST", "/api/chat/attachment-originals", body: body,
            contentType: "multipart/form-data; boundary=\(form.boundary)", timeout: 600
        ), session == self.session, let original = AttachmentOriginal(json: json), original.isValid else { return nil }
        return original
    }

    struct YouTubeTranscript {
        var videoID: String
        var url: String
        var title: String
        var author: String
        var lengthSeconds: Int
        var language: String
        var text: String
        var truncated: Bool
    }

    /// Fetches a video's captions through the server (`POST /api/youtube/transcript`).
    func youTubeTranscript(url: String) async throws -> YouTubeTranscript {
        var languages: [String] = []
        for tag in Locale.preferredLanguages + ["en"] where !languages.contains(tag) {
            languages.append(tag)
        }
        let json = try await api.send(
            "POST", "/api/youtube/transcript",
            body: ["url": url, "languages": Array(languages.prefix(8))],
            timeout: 90
        )
        guard let videoID = json["videoId"].string, let text = json["text"].string else {
            throw APIError.invalidResponse
        }
        return YouTubeTranscript(
            videoID: videoID,
            url: json["url"].string ?? url,
            title: json["title"].string ?? "",
            author: json["author"].string ?? "",
            lengthSeconds: json["lengthSeconds"].int ?? 0,
            language: json["language"].string ?? "",
            text: text,
            truncated: json["truncated"].bool ?? false
        )
    }

    /// The account's saved prompts, newest first, as the server lists them.
    func savedPrompts() async throws -> [SavedPrompt] {
        let json = try await api.send("GET", "/api/prompts/entries")
        return json["entries"].array.compactMap(SavedPrompt.init(json:))
    }
}

extension ChatStore.YouTubeTranscript {
    /// The file name the web app gives a transcript.
    var fileName: String {
        let cleaned = title.unicodeScalars
            .map { scalar -> String in
                let unsafe = CharacterSet.controlCharacters.contains(scalar)
                    || scalar.properties.generalCategory == .format
                    || "\\/:*?\"<>|".unicodeScalars.contains(scalar)
                return unsafe ? " " : String(scalar)
            }
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let clipped = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
        return "\(clipped.isEmpty ? "youtube-\(videoID)" : clipped) transcript.txt"
    }

    /// The transcript file's text, with the web app's header lines.
    var fileText: String {
        var header: [String] = []
        if !title.isEmpty { header.append("Title: \(title)") }
        if !author.isEmpty { header.append("Channel: \(author)") }
        if lengthSeconds > 0 { header.append("Duration: \(Self.duration(lengthSeconds))") }
        header.append("URL: \(url)")
        if !language.isEmpty { header.append("Captions: \(language)") }
        if truncated { header.append("Note: this transcript was truncated and stops before the video ends.") }
        return header.joined(separator: "\n") + "\n\n" + text + "\n"
    }

    private static func duration(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = (seconds % 3600) / 60, rest = seconds % 60
        let minuteText = hours > 0 ? String(format: "%02d", minutes) : String(minutes)
        let tail = "\(minuteText):\(String(format: "%02d", rest))"
        return hours > 0 ? "\(hours):\(tail)" : tail
    }
}

extension ChatStore {
    /// Errors that mean the session itself is gone, which `report` hands to
    /// the app shell instead of showing.
    static func isSessionError(_ error: Error) -> Bool {
        guard let apiError = error as? APIError else { return false }
        switch apiError {
        case .sessionExpired, .cloudflareAccessRequired, .passwordChangeRequired: return true
        default: return false
        }
    }
}
