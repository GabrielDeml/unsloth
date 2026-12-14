// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Loads a GGUF model with a chosen context length and KV cache type, as
/// the web app's Model panel does. It starts from the model's saved values
/// and shows the server's memory estimate for the choice.
struct LoadOptionsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let model: LocalModel
    var onLoad: (_ variant: String?, _ options: LoadOptions) -> Void

    @State private var variants: [GGUFVariant] = []
    @State private var variant: String?
    @State private var variantsResolved = false
    @State private var options = LoadOptions()
    /// The model's own context, when the server could read it.
    @State private var ceiling: Int?
    @State private var isReady = false
    @State private var estimate: LoadMemoryEstimate?
    @State private var isEstimating = false
    /// The server's dedicated GPU memory, when it has a size that means anything.
    @State private var gpuMemory: Double?

    private var chat: ChatStore { app.chat }

    private var contextChoices: [Int] {
        LoadOptions.contextChoices(
            ceiling: ceiling ?? max(LoadOptions.fallbackCeiling, options.contextLength),
            including: options.contextLength
        )
    }

    private var cacheTypes: [String] {
        guard let saved = options.cacheType, !LoadOptions.cacheTypes.contains(saved) else { return LoadOptions.cacheTypes }
        return LoadOptions.cacheTypes + [saved]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isReady {
                        if variants.count > 1 {
                            Picker("Quantization", selection: $variant) {
                                ForEach(variants) { item in
                                    Text(item.quant).tag(Optional(item.quant))
                                }
                            }
                        }
                        Picker("Context", selection: $options.contextLength) {
                            Text("Auto").tag(0)
                            ForEach(contextChoices, id: \.self) { tokens in
                                Text(LoadOptions.label(forContext: tokens)).tag(tokens)
                            }
                        }
                        Picker("KV cache", selection: $options.cacheType) {
                            Text("Auto").tag(String?.none)
                            ForEach(cacheTypes, id: \.self) { type in
                                Text(type).tag(Optional(type))
                            }
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }
                } header: {
                    Text(model.displayName)
                        .textCase(nil)
                } footer: {
                    if isReady {
                        VStack(alignment: .leading, spacing: 4) {
                            footer
                            if let gpuMemory, let warning = estimate?.gpuWarning(
                                gpuMemoryBytes: gpuMemory, autoContext: options.contextLength == 0
                            ) {
                                Text(warning)
                                    .foregroundStyle(Theme.destructive)
                            }
                        }
                    }
                }
                if isReady {
                    Section {
                        LabeledContent("Reasoning budget") {
                            TextField("unlimited", text: reasoningBudgetText)
                                .accessibilityLabel("Reasoning budget")
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                        }
                    } footer: {
                        Text("Maximum thinking tokens. Leave blank for unlimited; 0 turns reasoning off.")
                    }
                }
            }
            // The number pad has no key that closes it.
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Load options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Load") {
                        dismiss()
                        onLoad(variant, options)
                    }
                    .disabled(!isReady || chat.loadProgress != nil)
                }
            }
            .task { await resolveVariants() }
            .task { gpuMemory = await chat.gpuMemoryTotal() }
            .task(id: variantsResolved ? variant ?? "" : nil) {
                guard variantsResolved else { return }
                await readSaved()
            }
            // The budget does not change the memory a load takes.
            .task(id: isReady ? LoadOptions(contextLength: options.contextLength, cacheType: options.cacheType) : nil) {
                guard isReady else { return }
                await refreshEstimate()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Blank for unlimited, as in the web app.
    private var reasoningBudgetText: Binding<String> {
        Binding(
            get: { options.reasoningBudget < 0 ? "" : String(options.reasoningBudget) },
            set: { text in
                let digits = text.filter { $0.isASCII && $0.isNumber }
                options.reasoningBudget = digits.isEmpty
                    ? -1
                    : min(Int(digits) ?? LoadOptions.maxReasoningBudget, LoadOptions.maxReasoningBudget)
            }
        )
    }

    @ViewBuilder
    private var footer: some View {
        if options.contextLength == 0 {
            Text("Auto picks the largest context that fits in memory.")
        } else if let estimate {
            let size = ByteCountFormatter.string(fromByteCount: estimate.totalBytes, countStyle: .memory)
            if estimate.kvEstimable {
                Text("Needs about \(size) of memory with this context.")
            } else {
                Text("Needs at least \(size) of memory with this context. The KV cache size is unknown, so it will use more.")
            }
        } else if isEstimating {
            Text("Estimating memory…")
        }
    }

    /// A model with several downloaded quantizations offers them, starting
    /// from the one loaded now.
    private func resolveVariants() async {
        if model.requiresVariant {
            variants = await chat.downloadedVariants(of: model)
            let loaded = chat.status?.isServing(model) == true ? chat.status?.ggufVariant : nil
            variant = variants.first { $0.quant.caseInsensitiveCompare(loaded ?? "") == .orderedSame }?.quant
                ?? variants.first?.quant
        }
        variantsResolved = true
    }

    /// The saved values for the chosen quantization, and the model's own
    /// context, which tops the list of choices.
    private func readSaved() async {
        isReady = false
        async let saved = chat.savedLoadOptions(for: model, variant: variant)
        async let unpinned = chat.memoryEstimate(for: model, variant: variant, options: LoadOptions())
        let (values, auto) = await (saved, unpinned)
        guard !Task.isCancelled else { return }
        options = values
        ceiling = auto.flatMap { $0.contextIsPinned || $0.contextLength <= 0 ? nil : $0.contextLength }
        estimate = nil
        isReady = true
    }

    /// Auto is priced too, for the GPU memory warning.
    private func refreshEstimate() async {
        estimate = nil
        isEstimating = true
        // Picks in quick succession ask once.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let priced = await chat.memoryEstimate(for: model, variant: variant, options: options)
        guard !Task.isCancelled else { return }
        estimate = priced
        isEstimating = false
    }
}
