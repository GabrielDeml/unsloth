// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A Python or terminal call the server moved to the background because it
/// ran long, as `GET /api/inference/tool-tasks/by-label` reports it.
struct BackgroundTask: Equatable {
    enum State: String {
        case running, finished, stopped
    }

    var id: String
    var label: String
    var command: String
    var state: State
    var elapsedSeconds: Double
    var exitCode: Int?
    var stoppedBy: String?
    var outputLines: Int
    var tail: String
    var note: String

    init(json: JSONValue) {
        id = json["id"].string ?? ""
        label = json["label"].string ?? ""
        command = json["command"].string ?? ""
        state = State(rawValue: json["state"].string ?? "") ?? .running
        elapsedSeconds = json["elapsed_s"].double ?? 0
        exitCode = json["exit_code"].int
        stoppedBy = json["stopped_by"].string
        outputLines = json["output_lines"].int ?? 0
        tail = json["tail"].string ?? ""
        note = json["note"].string ?? ""
    }

    /// The output lines asked for on each look; the card says when there are more.
    static let tailLines = 40

    private static let stoppedBy: [String: String] = [
        "user": "Stopped by you",
        "model": "Stopped by the model",
        "chat_deleted": "Stopped",
        "account": "Stopped when the account was disabled",
        "shutdown": "Stopped when Unsloth shut down",
        "ceiling": "Stopped at the background time limit",
    ]

    /// One line for the card: "Running in background · 12 min",
    /// "Finished · 41 min", "Exit code 1 · 3 min".
    var summary: String {
        let elapsed = Self.duration(elapsedSeconds)
        switch state {
        case .running:
            return "Running in background · \(elapsed)"
        case .stopped:
            return "\(Self.stoppedBy[stoppedBy ?? ""] ?? "Stopped") · \(elapsed)"
        case .finished:
            if let exitCode, exitCode != 0 { return "Exit code \(exitCode) · \(elapsed)" }
            return "Finished · \(elapsed)"
        }
    }

    /// "45s", "12 min", "2 h 5 min".
    static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    /// For a sentence: "45 seconds", "12 minutes", "2 hours 5 minutes".
    static func longDuration(_ seconds: Double) -> String {
        func plural(_ count: Int, _ unit: String) -> String { "\(count) \(unit)\(count == 1 ? "" : "s")" }
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return plural(total, "second") }
        let minutes = total / 60
        if minutes < 60 { return plural(minutes, "minute") }
        let rest = minutes % 60
        return rest == 0 ? plural(minutes / 60, "hour") : "\(plural(minutes / 60, "hour")) \(plural(rest, "minute"))"
    }
}

/// What the card knows about a call's background task.
enum BackgroundTaskLookup: Equatable {
    /// Not asked yet.
    case loading
    /// The server has no task endpoints: the card stays as it was.
    case unsupported
    /// The server no longer tracks the task (it restarted, or the task
    /// ended long ago).
    case gone
    case ready(BackgroundTask)

    var summary: String {
        switch self {
        case .gone: return "Moved to the background · no longer tracked"
        case .ready(let task): return task.summary
        case .loading, .unsupported: return "Running in background"
        }
    }

    var isRunning: Bool {
        switch self {
        case .loading: return true
        case .ready(let task): return task.state == .running
        case .gone, .unsupported: return false
        }
    }
}

/// Reads the notice the server ends a call's result with when the call
/// moves to the background (`tool_tasks.handoff_text`).
enum BackgroundHandoff {
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?:^|\n)\[(?:Still running after [^\n\]]+? so it moved to the background as task|Started in the background as task|In the background as task) (bg-[a-z0-9]{8})\b[^\n]*Do not start it again\.\n- See its progress: background_task[\s\S]*\]\s*$"#
    )
    private static let opening = try! NSRegularExpression(
        pattern: #"(?:^|\n)\[(?:Still running after|Started in the background as task|In the background as task) "#
    )

    /// The task label, when the result is a hand-off.
    static func label(in text: String) -> String? {
        match(in: text)?.label
    }

    /// What the call printed before it moved, without the notice meant for
    /// the model.
    static func output(of text: String) -> String {
        let body = match(in: text).map { (text as NSString).substring(to: $0.offset) } ?? text
        let trimmed = body.replacingOccurrences(
            of: #"^Output so far(?: \(last \d+ of \d+ lines\))?:\n"#, with: "", options: .regularExpression
        )
        return trimmed == "No output yet." ? "" : trimmed
    }

    /// Read from the last opening: printed output can quote an earlier
    /// notice, and the server's own comes last.
    private static func match(in text: String) -> (label: String, offset: Int)? {
        let whole = NSRange(location: 0, length: (text as NSString).length)
        guard let last = opening.matches(in: text, range: whole).last else { return nil }
        let rest = NSRange(location: last.range.location, length: whole.length - last.range.location)
        guard let found = pattern.firstMatch(in: text, range: rest),
              let label = Range(found.range(at: 1), in: text) else { return nil }
        return (String(text[label]), found.range.location)
    }
}
