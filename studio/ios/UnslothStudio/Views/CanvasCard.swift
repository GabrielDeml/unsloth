// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

extension ToolCall {
    /// The page a `render_html` call drew, once its arguments are complete.
    var canvasCode: String? {
        argument("code").flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    /// The canvas's name as the web app's card shows it: the page's own
    /// `<title>`, else the title the model gave it.
    var canvasTitle: String {
        if let code = canvasCode, let title = Self.documentTitle(code) { return title }
        let given = argument("title")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // The card already says "HTML preview" under the title.
        return given.isEmpty || given == "HTML preview" ? "Untitled page" : given
    }

    private static func documentTitle(_ html: String) -> String? {
        guard let match = html.range(of: "<title[^>]*>[\\s\\S]*?</title>", options: [.regularExpression, .caseInsensitive])
        else { return nil }
        let inner = html[match]
            .replacingOccurrences(of: "^<title[^>]*>|</title>$", with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        let title = decodingEntities(inner)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? nil : String(title.prefix(120))
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "mdash": "\u{2014}", "ndash": "\u{2013}", "middot": "\u{00B7}", "hellip": "\u{2026}",
    ]

    private static let entity = try! NSRegularExpression(pattern: "&(#x[0-9a-f]+|#\\d+|\\w+);", options: .caseInsensitive)

    private static func decodingEntities(_ text: String) -> String {
        let source = text as NSString
        var result = ""
        var last = 0
        for match in entity.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: last, length: match.range.location - last))
            let body = source.substring(with: match.range(at: 1))
            var decoded: String?
            if body.hasPrefix("#") {
                let isHex = body.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                let point = UInt32(body.dropFirst(isHex ? 2 : 1), radix: isHex ? 16 : 10)
                if let point, point > 0, let scalar = Unicode.Scalar(point) { decoded = String(Character(scalar)) }
            } else {
                decoded = namedEntities[body.lowercased()]
            }
            result += decoded ?? source.substring(with: match.range)
            last = NSMaxRange(match.range)
        }
        return result + source.substring(from: last)
    }
}

/// A `render_html` call's page, as the web app shows a canvas: its title
/// over "HTML preview", opening the same sandboxed preview as an HTML block
/// in a reply.
struct CanvasCard: View {
    let code: String
    let title: String

    @State private var previewing = false

    var body: some View {
        Button {
            previewing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "globe")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.primary)
                    .frame(width: 36, height: 36)
                    .background(Theme.secondary, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.foreground)
                    Text("HTML preview")
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.mutedForeground)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(title) preview")
        .sheet(isPresented: $previewing) {
            HTMLPreviewSheet(html: code, title: title)
        }
        .presentsOverChat(previewing)
    }
}
