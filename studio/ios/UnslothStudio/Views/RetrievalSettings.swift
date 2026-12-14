// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The web app's Retrieval settings: how the model searches documents.
struct RetrievalSettingsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let chat = app.chat
        let tuning = chat.openChatRetrievalTuning
        NavigationStack {
            Form {
                Section {
                    Picker("Search mode", selection: Binding(
                        get: { tuning.mode },
                        set: { chat.setRetrievalTuning("ragMode", to: .string($0)) }
                    )) {
                        Text("Hybrid").tag("hybrid")
                        Text("Semantic only").tag("dense")
                        Text("BM25 only").tag("lexical")
                    }
                    SliderRow(title: "Passages (top K)", value: Binding(
                        get: { Double(tuning.topK) },
                        set: { chat.setRetrievalTuning("ragTopK", to: .number($0.rounded())) }
                    ), range: 1...20, step: 1)
                } footer: {
                    Text(chat.currentThread == nil
                         ? "For new chats and chats that don't set their own, in the web app too."
                         : "For this chat, in the web app too.")
                }
                Section {
                    Picker("Auto-retrieve documents", selection: Binding(
                        get: { tuning.autoInject },
                        set: { chat.setRetrievalTuning("ragAutoInject", to: .string($0)) }
                    )) {
                        Text("Auto").tag("auto")
                        Text("On").tag("on")
                        Text("Off").tag("off")
                    }
                    .pickerStyle(.segmented)
                    SliderRow(title: "Auto-retrieve threshold", value: Binding(
                        get: { tuning.autoInjectMinScore },
                        set: { chat.setRetrievalTuning("ragAutoInjectMinScore", to: .number(($0 * 100).rounded() / 100)) }
                    ), range: 0...1, step: 0.05)
                    .disabled(tuning.autoInject == "off")
                } header: {
                    Text("Auto-retrieve documents")
                } footer: {
                    Text("Search attached documents before answering. Auto turns retrieval on for smaller models (9B and below), which tend to answer from memory instead of searching, and leaves it to larger ones. On and Off force it either way.")
                }
            }
            .navigationTitle("Retrieval settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
