// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The account's personal memories and memory switch, as the web app's
/// Memory settings show them (`/api/settings/learned-memory`).
struct LearnedMemory: Equatable {
    struct Entry: Identifiable, Equatable {
        let key: String
        let value: String
        var id: String { key }
    }

    var enabled: Bool
    var revision: Int
    /// In the order the server sends them, which the web app lists.
    var entries: [Entry]
    var usedBytes: Int
    var maxBytes: Int

    /// `order` is the entry keys in the server's order; others go last.
    init?(json: JSONValue, order: [String]) {
        guard let enabled = json["enabled"].bool, let revision = json["revision"].int,
              let object = json["entries"].object else { return nil }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        self.enabled = enabled
        self.revision = revision
        entries = object.compactMap { key, entry in entry["value"].string.map { Entry(key: key, value: $0) } }
            .sorted { (rank[$0.key] ?? .max, $0.key) < (rank[$1.key] ?? .max, $1.key) }
        usedBytes = json["used_bytes"].int ?? 0
        maxBytes = json["max_bytes"].int ?? 0
    }

    init?(data: Data) {
        guard let json = try? JSONValue(data: data) else { return nil }
        self.init(json: json, order: Self.entryOrder(in: data))
    }

    /// The keys of the top-level `entries` object in the order they are
    /// written, which `JSONSerialization` does not keep.
    static func entryOrder(in data: Data) -> [String] {
        let bytes = [UInt8](data)
        var keys: [String] = []
        // The key each open object or array was found under.
        var path: [String?] = []
        var lastKey: String?
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\""):
                let start = index + 1
                index = start
                while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
                    index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1
                }
                let text = String(decoding: bytes[start..<min(index, bytes.count)], as: UTF8.self)
                var next = index + 1
                while next < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[next]) { next += 1 }
                if next < bytes.count, bytes[next] == UInt8(ascii: ":") {
                    lastKey = text
                    if path == [nil, "entries"] { keys.append(text) }
                }
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                path.append(lastKey)
                lastKey = nil
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                _ = path.popLast()
                lastKey = nil
            default:
                break
            }
            index += 1
        }
        return keys
    }
}

/// The memories behind one chat (`/api/chat/memory-context`): those saved
/// from it, and how many the chat's context limit leaves out.
struct ChatMemoryContext: Equatable {
    struct Fact: Identifiable, Equatable {
        /// "personal" or "project".
        let scope: String
        let key: String
        let value: String
        var id: String { scope + "." + key }
    }

    /// Whether memory is used in the chat.
    var enabled: Bool
    var savedHere: [Fact]
    var omitted: Int

    init?(json: JSONValue) {
        guard let status = json["status"].string, let omitted = json["omitted"].int else { return nil }
        enabled = status == "enabled"
        savedHere = json["saved_here"].array.compactMap { fact in
            guard let scope = fact["scope"].string, let key = fact["key"].string,
                  let value = fact["value"].string else { return nil }
            return Fact(scope: scope, key: key, value: value)
        }
        self.omitted = omitted
    }
}
