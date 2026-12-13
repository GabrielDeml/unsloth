// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// One server-sent event: the optional `event:` name and the joined `data:` payload.
struct ServerSentEvent: Equatable {
    var event: String?
    var data: String
}

/// Incremental server-sent-events decoder. Feed it lines as they arrive; it
/// returns a completed event whenever a blank line closes one.
struct SSEParser {
    private var event: String?
    private var data: [String] = []

    /// `line` must not include its trailing newline.
    mutating func feed(line: String) -> ServerSentEvent? {
        if line.isEmpty {
            return flush()
        }
        if line.hasPrefix(":") { return nil } // comment / keep-alive

        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }

        switch field {
        case "data": data.append(String(value))
        case "event": event = String(value)
        default: break
        }
        return nil
    }

    /// Emits whatever is buffered; call once when the stream ends.
    mutating func flush() -> ServerSentEvent? {
        defer {
            event = nil
            data.removeAll(keepingCapacity: true)
        }
        guard !data.isEmpty else { return nil }
        return ServerSentEvent(event: event, data: data.joined(separator: "\n"))
    }
}
