// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import UniformTypeIdentifiers

/// The web app's attachment limits, so a file the phone accepts is one the
/// web app would accept too.
enum AttachmentLimits {
    /// Per image, before it is downscaled.
    static let imageBytes = 20 * 1024 * 1024
    /// Text and source files, and the most text kept from any document.
    static let textBytes = 20 * 1024 * 1024
    /// PDFs, Office and other documents the server reads.
    static let documentBytes = 200 * 1024 * 1024

    static func megabytes(_ bytes: Int) -> Int { bytes / (1024 * 1024) }
}

/// A file attached in the composer. Its text is read when it is picked, so
/// sending never waits on a slow upload.
struct PendingDocument: Identifiable, Equatable {
    enum State: Equatable {
        case reading
        /// The text to store and send, already in the web app's wrapped form.
        case ready(String)
        case failed(String)
    }

    let id = UUID().uuidString.lowercased()
    var name: String
    var contentType: String
    var state: State = .reading

    var kind: String { DocumentText.kind(name: name, storedText: nil) }

    var attachment: MessageAttachment? {
        guard case .ready(let text) = state else { return nil }
        return MessageAttachment(id: id, name: name, contentType: contentType, text: text)
    }
}

/// How the web app wraps a document's text, so a document attached on the
/// phone reads the same in the web app, and the other way round.
enum DocumentText {
    /// Files the web app reads itself and labels with their type.
    private static let labels: [String: String] = [
        "pdf": "PDF", "docx": "DOCX", "xlsx": "XLSX", "xlsm": "XLSX", "pptx": "PPTX",
        "html": "HTML", "htm": "HTML", "rtf": "RTF", "odt": "ODT", "ods": "ODS",
    ]

    /// `[PDF: report.pdf]` and the like at the start of stored text.
    private static let labelPattern = #/^\[(PDF|DOCX|HTML|ODS|ODT|XLSX|PPTX|RTF): [^\n]*\]\n/#
    private static let tagPattern = #/^<(attachment|pasted_text) name=[^\n]*>\n/#

    /// The text as stored with the attachment and sent with the turn.
    static func stored(name: String, text: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if let label = labels[ext] {
            return "[\(label): \(name)]\n\(text)"
        }
        return "<attachment name=\(name)>\n\(text)\n</attachment>"
    }

    /// The note the web app appends when the server stopped reading early.
    static let truncationNote =
        "\n\n[Truncated: the text stops after \(AttachmentLimits.textBytes.formatted(.number.locale(Locale(identifier: "en_US")))) bytes.]"

    /// A short type for a chip: the stored label, else the file extension.
    static func kind(name: String, storedText: String?) -> String {
        if let storedText, let match = storedText.prefix(600).firstMatch(of: labelPattern) {
            return String(match.1)
        }
        let ext = (name as NSString).pathExtension
        return ext.isEmpty || ext.count > 8 ? "File" : ext.uppercased()
    }

    /// The document's own text, without the label or tag around it.
    static func body(of stored: String) -> String {
        let head = stored.prefix(4096)
        if let match = head.firstMatch(of: labelPattern) {
            return String(stored[match.range.upperBound...])
        }
        if let match = head.firstMatch(of: tagPattern) {
            let close = "\n</\(match.1)>"
            let start = match.range.upperBound
            guard stored.hasSuffix(close) else { return String(stored[start...]) }
            let end = stored.index(stored.endIndex, offsetBy: -close.count)
            return start <= end ? String(stored[start..<end]) : ""
        }
        return stored
    }

    /// Plain text the phone can read itself, as the web app does in the browser.
    /// HTML and RTF go to the server, which turns them into text.
    static func isPlainText(_ type: UTType) -> Bool {
        type.conforms(to: .text) && !type.conforms(to: .html) && !type.conforms(to: .rtf)
            && !type.conforms(to: .rtfd)
    }

    /// Image formats the phone decodes and sends to vision models.
    static func isPicture(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp"].contains(ext)
    }
}

/// YouTube video links, matched as the server matches them.
enum YouTubeLink {
    private static let watchHosts: Set<String> = [
        "youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com",
    ]
    private static let idPathPrefixes = ["/shorts/", "/embed/", "/live/", "/v/"]

    /// The first video link in `text`, if any. Cheap when there is none.
    static func first(in text: String) -> String? {
        guard text.range(of: "youtu", options: .caseInsensitive) != nil else { return nil }
        return text.split(whereSeparator: { $0.isWhitespace })
            .lazy
            .map(String.init)
            .first { videoID(in: $0) != nil }
    }

    static func videoID(in candidate: String) -> String? {
        guard candidate.count <= 2048,
              let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = components.host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = components.path
        var id = ""
        if host == "youtu.be" {
            id = path.drop { $0 == "/" }.split(separator: "/").first.map(String.init) ?? ""
        } else if !watchHosts.contains(host) {
            return nil
        } else if path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "watch" {
            id = components.queryItems?.first { $0.name == "v" }?.value ?? ""
        } else if let prefix = idPathPrefixes.first(where: { path.hasPrefix($0) }) {
            id = path.dropFirst(prefix.count).split(separator: "/").first.map(String.init) ?? ""
        }
        guard id.count == 11, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            return nil
        }
        return id
    }
}

/// A prompt saved in Studio (`GET /api/prompts/entries`).
struct SavedPrompt: Identifiable, Equatable {
    var id: String
    var name: String
    var text: String

    init?(json: JSONValue) {
        guard let id = json["id"].string, let text = json["text"].string else { return nil }
        self.id = id
        self.text = text
        let name = json["name"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = name.isEmpty ? "Untitled prompt" : name
    }

    var firstLine: String {
        text.split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { String($0.prefix(200)) } ?? ""
    }
}
