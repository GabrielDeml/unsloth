// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import UniformTypeIdentifiers

/// Audio clips for models that take audio, limited, sent and stored as the
/// web app's (`audio-utils.ts`, `audio-attachment-adapter.ts`, `pcm-recorder.ts`).
enum AudioClip {
    /// All of one message's clips together (`STT_AUDIO_RAW_MAX_BYTES`).
    static let maxBytes = 25 * 1024 * 1024
    static let maxBytesLabel = "25MB"
    /// Clips in one message (`_MAX_AUDIO_CLIPS_PER_REQUEST`); MLX models take one.
    static let maxClips = 8
    /// Recordings are 16 kHz 16-bit mono WAV, Whisper's own rate.
    static let sampleRate = 16_000
    static let wavHeaderBytes = 44
    /// A recording needs room for at least a second.
    static let minRecordingBytes = wavHeaderBytes + sampleRate * 2

    /// The web app's audio extensions, with the types it plays them as
    /// (`AUDIO_EXTENSION_MIMES`).
    private static let types: [String: String] = [
        "wav": "audio/wav", "mp3": "audio/mpeg", "mp2": "audio/mpeg", "m4a": "audio/mp4", "m4b": "audio/mp4",
        "ogg": "audio/ogg", "oga": "audio/ogg", "opus": "audio/opus", "flac": "audio/flac", "aac": "audio/aac",
        "aiff": "audio/aiff", "aif": "audio/aiff", "aifc": "audio/aiff", "caf": "audio/x-caf",
        "wma": "audio/x-ms-wma", "amr": "audio/amr", "weba": "audio/webm", "mka": "audio/x-matroska",
    ]

    /// Whether the web app takes a file of this name as audio. A file the
    /// phone reads as a document (go.mod) stays one.
    static func isAudio(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        if types[ext] != nil { return true }
        return !DocumentText.serverReads(name) && UTType(filenameExtension: ext)?.conforms(to: .audio) == true
    }

    static func contentType(of name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        return types[ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// The web app's name for a recording: `recording-2026-01-31T09-05-00.wav`, in UTC.
    static func recordingName(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return "recording-\(formatter.string(from: date)).wav"
    }

    /// A clip as the web app stores it on the message, so the chat opens the
    /// same there.
    static func attachment(id: String, name: String, contentType: String, data: Data) -> MessageAttachment {
        let raw: [String: Any] = [
            "id": id,
            "type": "file",
            "name": name,
            "contentType": contentType,
            // The server reads the container itself; the format only names it.
            "content": [["type": "audio", "audio": ["data": data.base64EncodedString(), "format": contentType == "audio/mpeg" ? "mp3" : "wav"]]],
            "status": ["type": "complete"],
        ]
        return MessageAttachment(id: id, name: name, contentType: contentType, raw: JSONValue(any: raw))
    }

    /// 16-bit mono PCM samples as a WAV file, with the plain 44-byte header
    /// the web app writes.
    static func wav(samples: Data, sampleRate: Int) -> Data {
        var data = Data(capacity: wavHeaderBytes + samples.count)
        func append(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func append32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func append16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        append("RIFF")
        append32(36 + samples.count)
        append("WAVE")
        append("fmt ")
        append32(16)
        append16(1)
        append16(1)
        append32(sampleRate)
        append32(sampleRate * 2)
        append16(2)
        append16(16)
        append("data")
        append32(samples.count)
        data.append(samples)
        return data
    }
}

extension MessageAttachment {
    /// The base64 audio of a clip attached to a message, in the web app's
    /// shapes (`{data, format}`, or a bare string in compare chats).
    var audioClipData: String? {
        guard let part = raw?["content"].array.first(where: { $0["type"].string == "audio" }) else { return nil }
        guard let value = part["audio"].string ?? part["audio"]["data"].string, !value.isEmpty else { return nil }
        if value.hasPrefix("data:"), let comma = value.firstIndex(of: ",") {
            return String(value[value.index(after: comma)...])
        }
        return value
    }

    /// The clip's size in bytes, read from its base64 length.
    var audioClipBytes: Int {
        guard let data = audioClipData else { return 0 }
        let padding = data.reversed().prefix { $0 == "=" }.count
        return data.utf8.count / 4 * 3 - padding
    }
}

extension ChatMessage {
    /// The base64 audio of the clips attached to this message.
    var audioClips: [String] { attachments.compactMap(\.audioClipData) }
}
