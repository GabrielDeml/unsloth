// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The message holding the current match of "Find in chat". `serial` changes
/// on every step, so stepping within one message marks it again.
struct FindMark: Equatable {
    let messageID: String
    let serial: Int
}

/// "Find in chat", under the top bar: searches the open chat's messages and
/// the text of its replies, ignoring case and accents, and steps through the
/// matches. Thinking, tool calls and attachments are not searched. A reply
/// is searched as its Markdown source, and the message holding the match is
/// marked rather than the words in it.
struct FindInChatBar: View {
    @Environment(AppModel.self) private var app
    /// Bumped to move focus into the field again.
    let focusRequest: Int
    /// Marks the message holding the current match, and scrolls to it when
    /// `scroll` is set; `nil` clears the mark.
    let onMark: (_ mark: FindMark?, _ scroll: Bool) -> Void
    let onClose: () -> Void

    @State private var query = ""
    /// The query `hits` were counted for.
    @State private var searchedQuery = ""
    @State private var hits: [FindHit] = []
    /// The current match, counted from the chat's first.
    @State private var active: Int?
    @State private var mark: FindMark?
    @State private var refresh: Task<Void, Never>?
    @State private var counter = FindCounter()
    @FocusState private var fieldFocused: Bool

    private var chat: ChatStore { app.chat }
    private var total: Int { hits.reduce(0) { $0 + $1.count } }

    var body: some View {
        HStack(spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.mutedForeground)
                    .accessibilityHidden(true)
                TextField("Find in chat", text: $query)
                    .focused($fieldFocused)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit {
                        step(1)
                        keepFocus()
                    }
                    // Shift-Return goes back, as on the web.
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        step(-1)
                        keepFocus()
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        onClose()
                        return .handled
                    }
                if !query.isEmpty, query == searchedQuery {
                    Text(counterText)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityLabel("\(counterText) matches")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 38)
            .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .padding(.trailing, 4)
            stepButton("chevron.up", label: "Previous match") { step(-1) }
            stepButton("chevron.down", label: "Next match") { step(1) }
            Button("Done", action: onClose)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.primary)
                .buttonStyle(.plain)
                .frame(minHeight: 38)
                .padding(.leading, 6)
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .task(id: focusRequest) {
            // After the actions menu has closed, which would otherwise keep the focus.
            try? await Task.sleep(for: .milliseconds(150))
            fieldFocused = true
        }
        .onChange(of: query) { _, _ in
            search(after: .milliseconds(100))
        }
        .onChange(of: chat.messages) { _, _ in
            // At most one count per interval while a reply streams, so the
            // count keeps up without searching on every token.
            guard refresh == nil, !searchedQuery.isEmpty else { return }
            search(after: .milliseconds(300))
        }
        .onDisappear { refresh?.cancel() }
    }

    /// The field lets go of the keyboard once Return is handled; take it
    /// back so the next step is one more press.
    private func keepFocus() {
        Task { @MainActor in fieldFocused = true }
    }

    private var counterText: String {
        let capped = hits.contains { $0.count >= FindCounter.limit } ? "+" : ""
        return "\(active.map { $0 + 1 } ?? 0) of \(total)\(capped)"
    }

    private var nothingFound: Bool {
        query.isEmpty || (query == searchedQuery && hits.isEmpty)
    }

    private func stepButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 36, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.iconForeground)
        .disabled(nothingFound)
        .opacity(nothingFound ? 0.35 : 1)
        .accessibilityLabel(label)
    }

    private func search(after delay: Duration) {
        refresh?.cancel()
        refresh = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            refresh = nil
            recount()
        }
    }

    /// Counts the matches again. A new query starts at the newest match, the
    /// one nearest the end of the chat; the same query keeps its place.
    private func recount() {
        let fresh = query != searchedQuery
        let previous = fresh ? nil : active.flatMap(locate)
        searchedQuery = query
        hits = query.isEmpty ? [] : counter.hits(for: query, in: chat.messages) { chat.speakerName(of: $0) }
        let total = total
        guard total > 0 else {
            active = nil
            setMark(nil, scroll: false)
            return
        }
        if fresh {
            show(total - 1, scroll: true)
        } else if let previous, let index = index(of: previous) {
            show(index, scroll: false)
        } else {
            show(min(active ?? total - 1, total - 1), scroll: false)
        }
    }

    private func step(_ delta: Int) {
        // A query still being typed is counted now, which already shows a match.
        if query != searchedQuery {
            refresh?.cancel()
            refresh = nil
            recount()
            return
        }
        let total = total
        guard total > 0 else { return }
        let start = active ?? (delta > 0 ? -1 : total)
        let next = ((start + delta) % total + total) % total
        show(next, scroll: true)
        AccessibilityNotification.Announcement("\(next + 1) of \(total)").post()
    }

    private func show(_ index: Int, scroll: Bool) {
        active = index
        guard let match = locate(index) else { return }
        if scroll || mark?.messageID != match.messageID {
            setMark(FindMark(messageID: match.messageID, serial: (mark?.serial ?? 0) + 1), scroll: scroll)
        }
    }

    private func setMark(_ newMark: FindMark?, scroll: Bool) {
        guard newMark != mark else { return }
        mark = newMark
        onMark(newMark, scroll)
    }

    /// The message holding match `index`, and which of its matches it is.
    private func locate(_ index: Int) -> (messageID: String, occurrence: Int)? {
        var base = 0
        for hit in hits {
            if index < base + hit.count { return (hit.messageID, index - base) }
            base += hit.count
        }
        return nil
    }

    private func index(of match: (messageID: String, occurrence: Int)) -> Int? {
        var base = 0
        for hit in hits {
            if hit.messageID == match.messageID {
                return match.occurrence < hit.count ? base + match.occurrence : nil
            }
            base += hit.count
        }
        return nil
    }
}

private struct FindHit {
    let messageID: String
    let count: Int
}

/// Counts the matches of a query in each message. Folding away case and
/// accents is the slow part, so each message's folded text is kept while
/// its text stays the same: a new query or a streaming reply then costs a
/// plain byte search.
private final class FindCounter {
    /// The most matches counted in one message, which bounds the cost of a
    /// one-letter query in a long chat.
    static let limit = 1000

    private var folded: [String: (text: String, bytes: [UInt8])] = [:]

    func hits(for query: String, in messages: [ChatMessage], speaker: (ChatMessage) -> String?) -> [FindHit] {
        let needle = Self.fold(query)
        var kept: [String: (text: String, bytes: [UInt8])] = [:]
        let hits = messages.compactMap { message -> FindHit? in
            // Turns the transcript does not draw.
            guard !message.isHiddenRoleplayTurn else { return nil }
            let text = message.displayText(speaker: speaker(message))
            let bytes = folded[message.id].flatMap { $0.text == text ? $0.bytes : nil } ?? Self.fold(text)
            kept[message.id] = (text, bytes)
            let count = Self.occurrences(of: needle, in: bytes)
            return count > 0 ? FindHit(messageID: message.id, count: count) : nil
        }
        folded = kept
        return hits
    }

    private static func fold(_ text: String) -> [UInt8] {
        Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
    }

    private static func occurrences(of needle: [UInt8], in text: [UInt8]) -> Int {
        guard let first = needle.first, text.count >= needle.count else { return 0 }
        var count = 0
        var start = 0
        let last = text.count - needle.count
        while count < limit, start <= last {
            if text[start] == first, text[start..<start + needle.count].elementsEqual(needle) {
                count += 1
                start += needle.count
            } else {
                start += 1
            }
        }
        return count
    }
}

/// Marks the message holding the current match: a tinted outline that
/// fades to a faint one, so the message stays findable.
struct FindMatchOutline: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        shape
            .fill(Theme.primary.opacity(settled ? 0.04 : 0.12))
            .overlay(shape.strokeBorder(Theme.primary.opacity(settled ? 0.35 : 0.9), lineWidth: 2))
            .padding(-8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task {
                try? await Task.sleep(for: .milliseconds(600))
                withAnimation(reduceMotion ? nil : .easeOut(duration: 1.2)) { settled = true }
            }
    }
}
