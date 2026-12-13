// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The attached files a chat's python tool can open, as the web app sends
/// them (`sandbox-attachments.ts`): every stored original in the history,
/// once per sandbox path, the newest 64. The server copies them into the
/// chat's sandbox before the tool loop starts.
struct SandboxAttachments {
    /// `sandbox_attachments`: each file's hash and its name in the sandbox.
    private(set) var entries: [(sha256: String, name: String)] = []
    private var carried = Set<String>()

    /// The server refuses a request with more.
    private static let limit = 64

    init(messages: [ChatMessage] = []) {
        var paths: [String] = []
        var hashes: [String: String] = [:]
        for message in messages {
            for attachment in message.attachments {
                guard let copy = Self.copy(of: attachment) else { continue }
                // A later copy of the same path counts as the newer one.
                if hashes[copy.path] != nil { paths.removeAll { $0 == copy.path } }
                paths.append(copy.path)
                hashes[copy.path] = copy.sha256
            }
        }
        for path in paths.suffix(Self.limit) {
            carried.insert(path)
            entries.append((hashes[path] ?? "", path.components(separatedBy: "/").last ?? path))
        }
    }

    var payload: [[String: String]] { entries.map { ["sha256": $0.sha256, "name": $0.name] } }

    /// The line the web app puts before an attached file's text, telling the
    /// model where python finds the file.
    func note(for attachment: MessageAttachment) -> String? {
        guard let copy = Self.copy(of: attachment), carried.contains(copy.path) else { return nil }
        let name = attachment.name
        let reader = Self.reader(for: copy.path)
        // The path holds no quote, backslash or control character, so this
        // is the JSON string the web app writes.
        let path = "\"\(copy.path)\""
        if DocumentText.isToolOnly(name), !Self.hasInlineText(attachment) {
            let open = reader.map { "; open it with \($0), where path = \(path)" } ?? ""
            return "[\(name) is saved at \(copy.path) in the python tool's working directory\(open)]"
        }
        let open = reader.map { "; \($0)" } ?? ""
        return "[\(name): its text is below, so answer from it. For calculations, the python tool has the file at path = \(path)\(open)]"
    }

    private static func copy(of attachment: MessageAttachment) -> (sha256: String, path: String)? {
        guard let original = attachment.original, original.isValid else { return nil }
        return (original.sha256, path(sha256: original.sha256, name: attachment.name))
    }

    /// Checked by content, not name: a file sent before its text was read
    /// holds only a placeholder.
    private static func hasInlineText(_ attachment: MessageAttachment) -> Bool {
        let texts = attachment.raw.map { raw in
            raw["content"].array.compactMap { $0["type"].string == "text" ? $0["text"].string : nil }
        } ?? [attachment.text].compactMap { $0 }
        return texts.contains { $0.hasPrefix("<attachment name=") }
    }

    // MARK: Path rule

    private static let nameBytes = 80

    /// Where the sandbox keeps a file; must match `sandbox_attachment_path`
    /// on the server, which recomputes it from the name sent.
    static func path(sha256: String, name: String) -> String {
        let unsafe = Set("/\\:*?\"<>|".unicodeScalars)
        var base = String(String.UnicodeScalarView(name.unicodeScalars.map { scalar in
            scalar.value < 0x20 || scalar.value == 0x7f || unsafe.contains(scalar) ? "_" : scalar
        }))
        base = trimmed(base, leading: true)
        if base.isEmpty { base = "attachment" }
        if base.utf8.count > nameBytes {
            let scalars = base.unicodeScalars
            var stem = base
            var ext = ""
            if let dot = scalars.lastIndex(of: "."), dot != scalars.startIndex {
                stem = String(scalars[..<dot])
                ext = String(scalars[dot...])
            }
            if ext.utf8.count > 16 { ext = "" }
            var room = nameBytes - ext.utf8.count
            var kept = String.UnicodeScalarView()
            for scalar in stem.unicodeScalars {
                room -= String(scalar).utf8.count
                if room < 0 { break }
                kept.append(scalar)
            }
            let short = trimmed(String(kept), leading: false)
            base = (short.isEmpty ? "attachment" : short) + ext
        }
        let device = String(base.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            .replacing(#/\s+$/#, with: "")
        if device.wholeMatch(of: #/(?i:CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])/#) != nil {
            base = "_" + base
        }
        return ".unsloth_attachments/\(sha256.prefix(12))/\(base)"
    }

    /// Without spaces and dots at the end, and at the start when `leading`.
    private static func trimmed(_ text: String, leading: Bool) -> String {
        var scalars = Substring(text).unicodeScalars
        while let last = scalars.last, last == " " || last == "." { scalars.removeLast() }
        while leading, let first = scalars.first, first == " " || first == "." { scalars.removeFirst() }
        return String(scalars)
    }

    // MARK: Readers

    /// How python opens a file, by extension, as the web app suggests it.
    static func reader(for name: String) -> String? {
        let lower = name.lowercased()
        return readers.first { entry in
            entry.extensions.split(separator: ",").contains { lower.hasSuffix($0) }
        }?.reader
    }

    private static let readers: [(extensions: String, reader: String)] = [
        (".csv", "pandas.read_csv(path)"),
        (".tsv", #"pandas.read_csv(path, sep="\t")"#),
        (".jsonl,.ndjson", "pandas.read_json(path, lines=True)"),
        (".json", "json.load(open(path))"),
        (".docx", "docx.Document(path)"),
        (
            ".pdf,.pptx,.pptm,.ppsx,.potx,.potm,.ppsm,.docm,.dotx,.dotm,.epub,.mobi,.fb2,.cbz,.xps,.oxps",
            "fitz.open(path)"
        ),
        // No reader for .ods/.odt or Excel: the raw zip XML confuses small models.
        (".odp,.odg", #"zipfile.ZipFile(path).read("content.xml")"#),
        (".zip,.jar,.whl,.apk,.kmz,.3mf,.vsdx", "zipfile.ZipFile(path)"),
        (".tar,.tar.gz,.tgz,.tar.bz2,.tbz2,.tbz,.tar.xz,.txz", "tarfile.open(path)"),
        (".gz", "gzip.open(path)"),
        (".bz2", "bz2.open(path)"),
        (".xz,.lzma", "lzma.open(path)"),
        (".parquet", "pandas.read_parquet(path)"),
        (".feather", "pandas.read_feather(path)"),
        (".arrow", "pyarrow.ipc.open_file(path).read_all()"),
        (".orc", "pyarrow.orc.read_table(path)"),
        (".sqlite,.sqlite3,.db,.gpkg,.mbtiles", "sqlite3.connect(path)"),
        (".duckdb", "duckdb.connect(path, read_only=True)"),
        (".npy,.npz", "numpy.load(path)"),
        (".dta", "pandas.read_stata(path)"),
        (".sas7bdat", "pandas.read_sas(path)"),
        (".xpt", #"pandas.read_sas(path, format="xport")"#),
        (".mat", "scipy.io.loadmat(path)"),
        (".safetensors", #"safetensors.safe_open(path, framework="numpy")"#),
        (".stl,.ply,.glb", #"open(path, "rb").read()"#),
        (".ttf,.otf,.woff", "fontTools.ttLib.TTFont(path)"),
        (".ttc", "fontTools.ttLib.TTCollection(path)"),
        (
            ".psd,.ico,.icns,.cur,.tga,.dds,.pcx,.ppm,.pgm,.pbm,.pnm,.qoi,.jp2,.j2k,.xbm,.xpm,.sgi,.fits",
            "PIL.Image.open(path)"
        ),
    ]
}
