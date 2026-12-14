// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Where a Markdown image's bytes come from. Like the web app, only images
/// carried in the reply (`data:`) or written into the chat's sandbox are
/// loaded; other addresses are never fetched, so a reply cannot make the
/// phone contact a server of its choosing.
enum MarkdownImageSource {
    private static let sandboxPrefix = "/api/inference/sandbox/"
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "avif"]

    /// The image `source` names, or nil when it is not one the app loads.
    /// `session` is the chat's sandbox, for a path that names none.
    static func resolve(_ source: String, session: String) -> ToolImage? {
        let trimmed = source.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("data:") { return dataImage(trimmed) }
        guard let file = sandboxFile(trimmed, session: session),
              let ext = fileExtension(file.path), imageExtensions.contains(ext) else { return nil }
        return .sandbox(session: file.session, file: file.path)
    }

    /// The sandbox file a reply's link opens, as in the web app: a relative
    /// path or the sandbox route, with an extension. A lone name needs a
    /// known file's extension and a first folder cannot look like a host,
    /// so `example.tech` and `docs.example.com/guide.html` stay sites.
    static func linkedFile(_ href: String, session: String) -> SandboxFile? {
        let trimmed = href.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix("#"), !trimmed.lowercased().hasPrefix("www."),
              let file = sandboxFile(trimmed, session: session),
              let ext = fileExtension(file.path), (1...8).contains(ext.count),
              ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        let segments = file.path.split(separator: "/")
        if segments.count == 1 { return linkExtensions.contains(ext) ? file : nil }
        let host = #"^(?:(?:[\p{L}\p{N}-]+\.)+(?:\p{L}{2,}|xn--[a-z\d-]+)|\d{1,3}(?:\.\d{1,3}){3})(?::\d+)?$"#
        return String(segments[0]).range(of: host, options: [.regularExpression, .caseInsensitive]) == nil ? file : nil
    }

    private static let linkExtensions = Set((
        "csv tsv json jsonl txt md markdown html htm pdf png jpg jpeg gif webp svg bmp py ipynb js ts sh "
            + "yaml yml toml xml log xlsx xls docx doc pptx odt ods zip tar gz parquet wav mp3 mp4 m4v webm mov"
    ).split(separator: " ").map(String.init))

    /// The sandbox file a relative path or the sandbox route names.
    private static func sandboxFile(_ trimmed: String, session: String) -> SandboxFile? {
        if trimmed.hasPrefix("//") || trimmed.hasPrefix("\\\\") || hasScheme(trimmed) { return nil }

        let withoutFragment = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let pieces = withoutFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(pieces.first ?? "")
        let isRoute = path.hasPrefix(sandboxPrefix)
        if path.hasPrefix("/"), !isRoute { return nil }

        var segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var named: String?
        if isRoute {
            // "/api/inference/sandbox/<session>/<file>", or "_" with the
            // session in the query.
            segments = Array(segments.dropFirst(4))
            guard !segments.isEmpty else { return nil }
            named = segments.removeFirst().removingPercentEncoding
            if pieces.count > 1,
               let query = URLComponents(string: "?" + pieces[1])?.queryItems?.first(where: { $0.name == "session" })?.value,
               !query.isEmpty {
                named = query
            }
        }
        // Decoded before it is judged, so an encoded ".." cannot reach
        // outside the sandbox.
        let decoded = segments.map { $0.removingPercentEncoding ?? $0 }
        guard !decoded.contains(where: { $0 == ".." || $0.contains("/") || $0.contains("\\")
            || $0.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } }) else { return nil }
        let parts = decoded.filter { $0 != "." }
        let sandbox = named.flatMap { $0.isEmpty ? nil : $0 } ?? session
        guard !parts.isEmpty, !sandbox.isEmpty else { return nil }
        return SandboxFile(session: sandbox, path: parts.joined(separator: "/"))
    }

    /// The lowercased extension of the path's last part, when it has a name before the dot.
    private static func fileExtension(_ path: String) -> String? {
        let name = path.split(separator: "/", omittingEmptySubsequences: false).last ?? ""
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return nil }
        return name[name.index(after: dot)...].lowercased()
    }

    private static func hasScheme(_ text: String) -> Bool {
        guard let colon = text.firstIndex(of: ":"), let first = text.first, first.isASCII, first.isLetter else { return false }
        return text[..<colon].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
    }

    /// A base64 `data:image/…` URL. SVG is left out: it cannot be drawn as
    /// a bitmap.
    private static func dataImage(_ source: String) -> ToolImage? {
        guard let comma = source.firstIndex(of: ",") else { return nil }
        let header = source[source.index(source.startIndex, offsetBy: 5)..<comma].lowercased()
        let parameters = header.split(separator: ";")
        guard let mimeType = parameters.first, mimeType.hasPrefix("image/"), !mimeType.contains("svg"),
              parameters.contains("base64") else { return nil }
        return .inline(data: String(source[source.index(after: comma)...]), mimeType: String(mimeType))
    }
}
