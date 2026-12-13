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

    /// Asks the server for a document's text (`POST /api/rag/extract-text`),
    /// the same endpoint the web app uses for files it cannot read itself.
    func extractText(of data: Data, name: String, contentType: String) async throws -> ExtractedText {
        let boundary = "unsloth-" + UUID().uuidString
        // The server only needs the extension; quotes and line breaks would
        // break the header.
        let safeName = name.map { "\"\r\n".contains($0) ? "_" : String($0) }.joined()
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n".utf8))
        body.append(Data("Content-Type: \(contentType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let json: JSONValue
        do {
            json = try await api.send(
                "POST", "/api/rag/extract-text", body: body,
                contentType: "multipart/form-data; boundary=\(boundary)", timeout: 600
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
