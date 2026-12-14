// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// What the server knows about one cloud model, as the web app's model
/// info dialog shows it: what it accepts and makes, its context window,
/// its longest answer and its reasoning.
struct CloudModelInfoSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let modelID: String
    let connection: ProviderConnection

    @State private var info: CloudModelInfo?
    @State private var isLoading = true

    private static let modalityLabels = ["text": "Text", "image": "Images", "audio": "Audio", "video": "Video", "pdf": "PDF"]

    private var accepts: String {
        if let inputs = info?.inputs, !inputs.isEmpty {
            return inputs.map { Self.modalityLabels[$0] ?? $0 }.joined(separator: " · ")
        }
        let vision = app.chat.providerTraits[connection.providerType]?.supportsVision ?? ProviderTraits().supportsVision
        return vision ? "Text · Images" : "Text"
    }

    private var makesImages: Bool {
        CloudModel(
            providerID: connection.id, providerType: connection.providerType, providerName: connection.name,
            modelID: modelID, baseURL: connection.baseURL, apiType: connection.apiType
        ).makesImages
    }

    private var reasoning: String {
        guard let info, info.reasoning else { return "No" }
        let levels = info.efforts.filter { $0 != "none" }
        return (levels.isEmpty ? "Supported" : levels.joined(separator: " · "))
            + (info.reasoningMandatory ? " (always on)" : "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Model ID") {
                        Text(modelID)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                    LabeledContent("Connection", value: connection.name)
                    if let endpoint = connection.baseURL, !endpoint.isEmpty {
                        LabeledContent("Endpoint") {
                            Text(endpoint)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
                Section {
                    if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        LabeledContent("Accepts", value: accepts)
                        if makesImages {
                            LabeledContent("Generates", value: "Images")
                        }
                        LabeledContent("Context window", value: tokens(info?.contextWindow) ?? "Not published")
                        LabeledContent("Max output", value: tokens(info?.maxOutputTokens) ?? "Follows the connection")
                        LabeledContent("Reasoning", value: reasoning)
                    }
                }
            }
            .navigationTitle(modelID)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                info = await app.chat.cloudModelInfo(modelID, in: connection)
                isLoading = false
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func tokens(_ count: Int?) -> String? {
        count.map { "\($0.formatted()) tokens" }
    }
}
