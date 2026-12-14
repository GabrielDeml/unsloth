// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import WidgetKit

@main
struct UnslothWidgets: WidgetBundle {
    var body: some Widget {
        ModelChatWidget()
    }
}

/// A Lock Screen widget that opens a new chat with the model chosen when it
/// was set up, or a plain new chat before one is chosen.
struct ModelChatWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "ModelChat", intent: ModelChatConfiguration.self, provider: ModelChatProvider()) { entry in
            ModelChatView(model: entry.model)
                .widgetURL(SharedChatModels.chatURL(modelID: entry.model?.id))
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Chat with a model")
        .description("Opens a new chat with the model you choose.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct ModelChatEntry: TimelineEntry {
    let date: Date
    let model: ChatModelEntity?
}

struct ModelChatProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ModelChatEntry {
        ModelChatEntry(date: .now, model: nil)
    }

    func snapshot(for configuration: ModelChatConfiguration, in context: Context) async -> ModelChatEntry {
        ModelChatEntry(date: .now, model: configuration.model)
    }

    func timeline(for configuration: ModelChatConfiguration, in context: Context) async -> Timeline<ModelChatEntry> {
        Timeline(entries: [ModelChatEntry(date: .now, model: configuration.model)], policy: .never)
    }
}

struct ModelChatView: View {
    @Environment(\.widgetFamily) private var family
    let model: ChatModelEntity?

    private var name: String? { model.map { Self.shortName($0.name) } }

    var body: some View {
        switch family {
        case .accessoryCircular:
            let word = name.flatMap(Self.word)
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: word == nil ? 22 : 16, weight: .semibold))
                    if let word {
                        Text(word)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .padding(4)
                .widgetAccentable()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name.map { "New chat with \($0)" } ?? "New chat")
        case .accessoryInline:
            Label(name ?? "New chat", systemImage: "bubble.left")
        default:
            VStack(alignment: .leading, spacing: 2) {
                Label("New chat", systemImage: "bubble.left.fill")
                    .font(.headline)
                    .widgetAccentable()
                Text(name ?? "Choose a model")
                    .font(.subheadline)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The name as the Lock Screen shows it: the last part of a repo id or
    /// path, without the "-GGUF" ending or a "(…)" suffix.
    static func shortName(_ name: String) -> String {
        var short = name.split(separator: "/").last.map(String.init) ?? name
        if short.hasSuffix(")"), let open = short.lastIndex(of: "("), open > short.startIndex {
            short = short[..<open].trimmingCharacters(in: .whitespaces)
        }
        for suffix in ["-GGUF", "-gguf", ".gguf"] where short.hasSuffix(suffix) && short.count > suffix.count {
            short.removeLast(suffix.count)
        }
        return short.isEmpty ? name : short
    }

    /// The name's first word ("gemma", "claude", "Qwen3") when it is short
    /// enough for the round widget.
    static func word(_ name: String) -> String? {
        let word = name.split(whereSeparator: { "-_ .:".contains($0) }).first.map(String.init) ?? name
        return word.count <= 7 ? word : nil
    }
}
