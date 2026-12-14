// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A video for a model that reads video, sent and stored as the web app's
/// (`video-utils.ts`, `video-attachment-adapter.ts`).
enum VideoClip {
    /// The server takes up to 256 MB (`_MAX_VIDEO_BYTES`). The phone holds
    /// the video as base64 while it is saved and sent, a third larger and
    /// copied into each request, so it stops well short of that.
    static let maxBytes = 100 * 1024 * 1024
    static let maxBytesLabel = "100 MB"
    static let serverMaxBytesLabel = "256 MB"

    /// The web app's video extensions and the types it sends them as.
    private static let types: [String: String] = [
        "mp4": "video/mp4", "m4v": "video/x-m4v", "mov": "video/quicktime", "webm": "video/webm",
        "mkv": "video/x-matroska", "avi": "video/x-msvideo", "mpg": "video/mpeg", "mpeg": "video/mpeg",
        "wmv": "video/x-ms-wmv", "flv": "video/x-flv", "3gp": "video/3gpp", "3g2": "video/3gpp2",
        "ogv": "video/ogg", "m2ts": "video/mp2t",
    ]

    static func isVideo(_ name: String) -> Bool {
        types[(name as NSString).pathExtension.lowercased()] != nil
    }

    /// The server reads the container itself; the type only has to say video.
    static func contentType(of name: String) -> String {
        types[(name as NSString).pathExtension.lowercased()] ?? "video/mp4"
    }

    /// Connections the server forwards video to (`_VIDEO_URL_PROVIDER_TYPES`);
    /// it refuses video for every other provider.
    static func connectionTakesVideo(_ model: CloudModel) -> Bool {
        switch model.providerType {
        case "vllm", "llama_cpp", "ollama": return true
        case "custom": return model.apiType != "responses"
        default: return false
        }
    }

    /// A video as the web app stores it on the message, so the chat opens
    /// the same there.
    static func attachment(id: String, name: String, contentType: String, base64: String) -> MessageAttachment {
        let raw: [String: Any] = [
            "id": id,
            "type": "file",
            "name": name,
            "contentType": contentType,
            "content": [["type": "file", "filename": name, "data": base64, "mimeType": contentType]],
            "status": ["type": "complete"],
        ]
        return MessageAttachment(id: id, name: name, contentType: contentType, raw: JSONValue(any: raw))
    }
}

extension MessageAttachment {
    /// The base64 of a video attached to a message: a file part with a
    /// video type, as the web app reads it.
    var videoClipData: String? {
        guard let part = raw?["content"].array.first(where: {
            $0["type"].string == "file" && ($0["mimeType"].string ?? "").lowercased().hasPrefix("video/")
        }), let value = part["data"].string, !value.isEmpty else { return nil }
        if value.hasPrefix("data:"), let comma = value.firstIndex(of: ",") {
            return String(value[value.index(after: comma)...])
        }
        return value
    }

    var videoMIMEType: String {
        raw?["content"].array.first { $0["type"].string == "file" }?["mimeType"].string ?? contentType
    }

    /// The video's size in bytes, read from its base64 length.
    var videoClipBytes: Int {
        guard let data = videoClipData else { return 0 }
        return data.utf8.count / 4 * 3
    }
}

extension ChatMessage {
    var videoClips: [String] { attachments.compactMap(\.videoClipData) }
}
