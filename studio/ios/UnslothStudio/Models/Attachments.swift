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
        /// An audio clip for a model that takes audio, as it is stored.
        case audio(MessageAttachment)
        /// A video for a model that reads video, as it is stored.
        case video(MessageAttachment)
    }

    let id = UUID().uuidString.lowercased()
    var name: String
    var contentType: String
    var state: State = .reading
    /// The file itself, stored on the server for the code sandbox.
    var original: AttachmentOriginal?
    var originalStoredAt: Date?

    var kind: String { DocumentText.kind(name: name, storedText: nil) }

    var attachment: MessageAttachment? {
        if case .audio(let clip) = state { return clip }
        if case .video(let video) = state { return video }
        guard case .ready(let text) = state else { return nil }
        return MessageAttachment(id: id, name: name, contentType: contentType, text: text, original: freshOriginal)
    }

    /// The server removes a stored file no message names after an hour, so
    /// one stored long before sending is left out, like the web app's
    /// half-hour limit, rather than named in the message and missing.
    private var freshOriginal: AttachmentOriginal? {
        guard let original, let originalStoredAt, Date().timeIntervalSince(originalStoredAt) < 30 * 60 else { return nil }
        return original
    }
}

/// A document's original file as the server stores it
/// (`POST /api/chat/attachment-originals`), recorded on the attachment as
/// `original` in the web app's shape, so python can open the real file.
struct AttachmentOriginal: Equatable {
    var sha256: String
    var sizeBytes: Int

    init(sha256: String, sizeBytes: Int) {
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
    }

    init?(json: JSONValue) {
        guard let sha256 = json["sha256"].string, let size = json["sizeBytes"].int else { return nil }
        self.init(sha256: sha256, sizeBytes: size)
    }

    var payload: [String: Any] { ["sha256": sha256, "sizeBytes": sizeBytes] }

    /// A hash the server can find a file by.
    var isValid: Bool {
        sha256.utf8.count == 64 && sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Kept even without the code tools, as the web app keeps them.
    static func alwaysKept(_ name: String) -> Bool {
        ["pdf", "docx", "xlsx", "xlsm", "pptx"].contains((name as NSString).pathExtension.lowercased())
    }

    /// The server's cap on an original: larger files are not sent at all.
    static func maxBytes(_ name: String) -> Int {
        let ext = (name as NSString).pathExtension.lowercased()
        return toolOnlyExtensions.contains(ext) ? 200 * 1024 * 1024 : 50 * 1024 * 1024
    }

    /// Formats only python opens, which the server gives a larger cap
    /// (`TOOL_ONLY_EXTENSIONS` in the backend), among those the phone attaches.
    private static let toolOnlyExtensions: Set<String> = ["docm", "dotx", "dotm", "potx", "potm", "ppsm", "odp", "epub"]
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

    /// The file types the server reads (`UPLOAD_EXTS` in the backend's RAG
    /// config): documents, and text and source files.
    private static let serverExtensions = Set("""
        pdf txt md markdown docx html htm
        doc docm dotx dotm xls xlt xlsx xlsm xltx xltm ppt pps pptx pptm potx potm ppsx ppsm odt ods odp
        ott ots otp msg eml mht mhtml rtf epub xhtml xht
        text log mdx rst adoc asciidoc org textile wiki tex latex sty cls bib rmd qmd srt vtt sbv ass
        ssa sub lrc csv tsv psv json jsonl ndjson jsonc json5 geojson kml gpx har avsc xml yaml yml toml
        ini cfg conf cnf env properties plist edn ron cue lock mod sum reg desktop service po pot
        strings resx xliff xlf ics vcf mbox m3u8 pls css scss sass less styl svg vue svelte astro
        pug jade haml slim ejs erb hbs handlebars mustache njk jinja jinja2 j2 twig liquid cshtml razor
        aspx jsp tpl qml js jsx mjs cjs ts tsx mts cts py pyi pyx pxd ipynb java kt kts scala groovy
        gradle sbt clj cljs cljc c h cc cpp hpp cxx hxx hh ipp inl cu cuh rs go zig odin nim nims nimble
        cr d v sv svh vhd vhdl asm s cs vb vbs fs fsi fsx csproj vbproj fsproj sln props targets m mm
        swift applescript metal rb rake gemspec podspec php pl pm r jl lua tcl dart hx hs lhs ml mli ex
        exs erl hrl rkt scm ss lisp lsp cl el pas pp ada adb ads cob cbl f for f90 f95 f03 sas awk sed
        m4 sol move cairo mojo gd sqf sh bash zsh fish ksh csh tcsh nu ps1 psm1 psd1 bat cmd sql psql
        plsql hql cql graphql gql proto thrift capnp prisma tf tfvars tfstate hcl nix dhall bicep
        dockerfile containerfile makefile mk mak cmake ninja bzl bazel star starlark gn gni pro pri
        cabal opam glsl frag vert geom comp hlsl wgsl shader mmd mermaid puml plantuml dot gv feature
        robot http rest diff patch
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Whether the server can read a file of this name.
    static func serverReads(_ name: String) -> Bool {
        serverExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Formats only the python tool opens (`TOOL_ONLY_ATTACHMENT_EXTENSIONS`
    /// in the web app); the model gets a note instead of their text.
    static func isToolOnly(_ name: String) -> Bool {
        let lower = name.lowercased()
        return toolOnlyExtensions.contains { lower.hasSuffix($0) }
    }

    private static let toolOnlyExtensions = """
        .parquet .feather .arrow .orc .dta .sas7bdat .xpt .mat .npy .npz .safetensors
        .sqlite .sqlite3 .db .gpkg .mbtiles .duckdb
        .zip .jar .whl .apk .tar .gz .tgz .bz2 .tbz2 .tbz .xz .txz .lzma
        .epub .mobi .fb2 .cbz .xps .oxps .docm .dotx .dotm .potx .potm .ppsm .odp .odg .vsdx
        .stl .3mf .ply .glb .kmz .ttf .otf .ttc .woff
        .psd .ico .icns .cur .tga .dds .pcx .ppm .pgm .pbm .pnm .qoi .jp2 .j2k .xbm .xpm .sgi .fits
        """.split(whereSeparator: \.isWhitespace).map(String.init)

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

    /// The first video link in `text` not in `excluded`, if any. Cheap
    /// when there is none.
    static func first(in text: String, excluding excluded: Set<String> = []) -> String? {
        guard text.range(of: "youtu", options: .caseInsensitive) != nil else { return nil }
        return text.split(whereSeparator: { $0.isWhitespace })
            .lazy
            .map(String.init)
            .first { !excluded.contains($0) && videoID(in: $0) != nil }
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
    /// Milliseconds, kept so an edit does not move the prompt in the list.
    var createdAt: Int64?

    init?(json: JSONValue) {
        guard let id = json["id"].string, let text = json["text"].string else { return nil }
        self.id = id
        self.text = text
        createdAt = json["createdAt"].double.flatMap { Int64(exactly: $0.rounded()) }
        let name = json["name"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = name.isEmpty ? "Untitled prompt" : name
    }

    var firstLine: String {
        text.split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { String($0.prefix(200)) } ?? ""
    }
}
