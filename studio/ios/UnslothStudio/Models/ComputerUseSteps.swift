// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A computer-use call in words, as the web app's card says it
/// (features/computer-use/summary.ts): the user approves what they can
/// read, not JSON.
extension ToolCall {
    /// One line per action: the call's own, then the ones it chains.
    var computerSteps: [String] {
        guard let raw = computerArguments else { return [] }
        let first = ComputerUseWords.hasAction(raw) ? [raw] : []
        let rest = ComputerUseWords.chain(raw)?.compactMap(\.object) ?? []
        return (first + rest).map(ComputerUseWords.one)
    }

    /// The model's own reason for the call, cut to a line.
    var computerWhy: String? {
        let why = (argumentValues["why"].string ?? "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !why.isEmpty else { return nil }
        return why.count > 80 ? String(why.prefix(79)) + "…" : why
    }

    /// Whether the steps say all the call does. When they do not, the call
    /// as sent is shown under them, so what is approved is never less than
    /// what runs.
    var computerStepsSayAll: Bool {
        guard let raw = computerArguments else { return false }
        let chain = ComputerUseWords.chain(raw)
        let isWrapper = chain != nil && !ComputerUseWords.hasAction(raw)
        let items = [JSONValue.object(raw)] + (chain ?? [])
        return items.enumerated().allSatisfy { index, item in
            guard let fields = item.object,
                  fields.keys.allSatisfy(ComputerUseWords.said.contains),
                  ComputerUseWords.pointSaid(fields) else { return false }
            // An action the steps have no words for; a bare wrapper around a chain is not one.
            return (index == 0 && isWrapper) || !ComputerUseWords.one(fields).hasPrefix("Do: ")
        }
    }

    /// The call as sent, for reading under or instead of the steps.
    var computerCallAsSent: String {
        ComputerUseWords.repeatsKey(arguments) ? arguments : formattedArguments
    }

    /// Foundation keeps the first of a repeated key where the server keeps
    /// the last, so a call that repeats one is not put in words.
    private var computerArguments: [String: JSONValue]? {
        ComputerUseWords.repeatsKey(arguments) ? nil : argumentValues.object
    }

    /// Screen text the server fenced off for the model, without the fences.
    static func plainComputerResult(_ text: String) -> String {
        text.replacingOccurrences(of: "</?untrusted_screen_text>", with: "", options: .regularExpression)
    }
}

private enum ComputerUseWords {
    typealias Raw = [String: JSONValue]

    /// Fields the steps put in words; a call carrying any other is not fully said.
    static let said: Set<String> = [
        "action", "type", "x", "y", "to_x", "to_y", "coordinate", "coordinates", "text", "submit", "keys", "key",
        "direction", "scroll_direction", "name", "why", "then", "actions", "steps", "seconds", "amount", "region",
        "display",
    ]

    static func chain(_ raw: Raw) -> [JSONValue]? {
        for key in ["then", "actions", "steps"] {
            if case .array(let items)? = raw[key] { return items }
        }
        return nil
    }

    static func hasAction(_ raw: Raw) -> Bool {
        truthy(raw["action"]) || truthy(raw["type"])
    }

    private static func actionName(_ raw: Raw) -> String {
        text(truthy(raw["action"]) ? raw["action"] : raw["type"]).lowercased()
    }

    static func one(_ raw: Raw) -> String {
        let action = actionName(raw)
        switch action {
        case "screenshot":
            return "Look at the screen"
        case "zoom":
            return "Look closer at part of the screen"
        case "click", "left_click":
            return "Click at \(point(raw))"
        case "double_click":
            return "Double-click at \(point(raw))"
        case "right_click":
            return "Right-click at \(point(raw))"
        case "move", "mouse_move":
            return "Move the pointer to \(point(raw))"
        case "drag", "left_click_drag":
            return "Drag from \(point(raw)) to \(point(raw, prefix: "to_"))"
        case "scroll":
            let named = text(truthy(raw["direction"]) ? raw["direction"] : raw["scroll_direction"])
            let at = raw["x"] != nil || raw["coordinate"] != nil || raw["coordinates"] != nil ? " at \(point(raw))" : ""
            return "Scroll \(named.isEmpty ? "down" : named)\(at)"
        case "type":
            // As the server reads it: one line end at the very end is an Enter.
            var typed = text(nonNull(raw["text"]) ?? raw["content"])
                .replacingOccurrences(of: "\r\n?", with: "\n", options: .regularExpression)
            var submit = raw["submit"] == .bool(true) || raw["press_enter"] == .bool(true)
            if typed.hasSuffix("\n"), !typed.dropLast().contains("\n") {
                typed.removeLast()
                submit = true
            }
            return "Type \"\(typed)\"\(submit ? " and press Enter" : "")"
        case "key", "keypress":
            // The first of these the server finds set.
            let value = ["keys", "key", "text"].lazy.compactMap { raw[$0] }
                .first { $0 != .null && $0 != .string("") && $0 != .array([]) }
            return "Press \(keys(value))"
        case "wait":
            return "Wait"
        case "open_app":
            let name = plain((truthy(raw["name"]) ? raw["name"] : raw["text"]) ?? .null)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return "Open \(name.isEmpty ? "an application" : name)"
        default:
            return action.isEmpty ? "Use the computer" : "Do: \(action)"
        }
    }

    /// x and y first, as the server reads them, so the step names the point clicked.
    private static func point(_ raw: Raw, prefix: String = "") -> String {
        let x = raw[prefix + "x"], y = raw[prefix + "y"]
        if prefix.isEmpty, !(given(x) && given(y)), case .array(let pair)? = coordinatePair(raw), pair.count == 2 {
            return "(\(number(pair[0])), \(number(pair[1])))"
        }
        return "(\(number(x)), \(number(y)))"
    }

    /// A point the steps print as written; a box or a bad value keeps the call shown as sent.
    static func pointSaid(_ raw: Raw) -> Bool {
        // Without to_x and to_y the server ends a drag at a point the step does not name.
        if ["drag", "left_click_drag"].contains(actionName(raw)),
           !(given(raw["to_x"]) && given(raw["to_y"])) {
            return false
        }
        if let pair = coordinatePair(raw), !(given(raw["x"]) && given(raw["y"])) {
            guard case .array(let values) = pair, values.count == 2 else { return false }
            return values.allSatisfy(isNumber)
        }
        return ["x", "y", "to_x", "to_y"].allSatisfy { raw[$0].map(isNumber) ?? true }
    }

    /// Whether an object in this JSON names a key twice.
    static func repeatsKey(_ json: String) -> Bool {
        let bytes = Array(json.utf8)
        // The keys of each open object; nil for an array.
        var open: [Set<String>?] = []
        var expectsKey = false
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "{"):
                open.append([])
                expectsKey = true
            case UInt8(ascii: "["):
                open.append(nil)
                expectsKey = false
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                _ = open.popLast()
                expectsKey = false
            case UInt8(ascii: ","):
                if case .some(.some(_)) = open.last { expectsKey = true }
            case UInt8(ascii: "\""):
                var end = index + 1
                while end < bytes.count, bytes[end] != UInt8(ascii: "\"") {
                    end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1
                }
                if expectsKey, end < bytes.count, case var keys?? = open.last {
                    // Decoded, so an escaped spelling of a key is the same key.
                    let quoted = Data(bytes[index...end])
                    let key = (try? JSONSerialization.jsonObject(with: quoted, options: .fragmentsAllowed)) as? String
                        ?? String(decoding: quoted, as: UTF8.self)
                    guard keys.insert(key).inserted else { return true }
                    open[open.count - 1] = keys
                    expectsKey = false
                }
                index = end
            default:
                break
            }
            index += 1
        }
        return false
    }

    /// `coordinate`, else `coordinates` as given, even when it is null.
    private static func coordinatePair(_ raw: Raw) -> JSONValue? {
        nonNull(raw["coordinate"]) ?? raw["coordinates"]
    }

    /// The server's rule: a list holding any "a+b" is one shortcut per item, else one chord.
    private static func keys(_ value: JSONValue?) -> String {
        if case .array(let items)? = value {
            let names = items.compactMap { item -> String? in
                let name = plain(item)
                return name.isEmpty ? nil : name
            }
            let shortcuts = names.contains { $0.contains("+") && $0 != "+" }
            return names.joined(separator: shortcuts ? ", then " : "+")
        }
        let written = text(value)
        if written == " " { return "space" }
        return written.split(whereSeparator: \.isWhitespace).joined(separator: ", then ")
    }

    private static func number(_ value: JSONValue?) -> String {
        let parsed: Double?
        switch value {
        case .number(let number)?:
            parsed = number
        case .string(let string)?:
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            parsed = trimmed.isEmpty ? nil : Double(trimmed)
        default:
            parsed = nil
        }
        guard let parsed, parsed.isFinite else { return "?" }
        // Halves round up, as JavaScript's Math.round does.
        let rounded = (parsed + 0.5).rounded(.down)
        return abs(rounded) < 1e15 ? String(Int(rounded)) : String(rounded)
    }

    private static func isNumber(_ value: JSONValue) -> Bool { number(value) != "?" }

    private static func text(_ value: JSONValue?) -> String { value?.string ?? "" }

    /// A key name as the server reads it.
    private static func plain(_ value: JSONValue) -> String {
        switch value {
        case .string(let string): return string
        case .number(let number): return number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .bool(let bool): return String(bool)
        default: return ""
        }
    }

    private static func nonNull(_ value: JSONValue?) -> JSONValue? {
        value == .null ? nil : value
    }

    private static func given(_ value: JSONValue?) -> Bool {
        guard let value else { return false }
        return value != .null && value != .string("")
    }

    private static func truthy(_ value: JSONValue?) -> Bool {
        switch value {
        case nil, .null?: return false
        case .bool(let bool)?: return bool
        case .number(let number)?: return number != 0 && !number.isNaN
        case .string(let string)?: return !string.isEmpty
        default: return true
        }
    }
}
