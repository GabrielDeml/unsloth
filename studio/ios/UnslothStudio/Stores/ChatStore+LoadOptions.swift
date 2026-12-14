// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A GGUF model's context length and KV cache type for one load, sent next
/// to `use_saved_settings` so every other saved launch setting still applies.
struct LoadOptions: Equatable {
    /// Tokens of context; 0 lets the server fit the largest that fits memory.
    var contextLength = 0
    /// llama.cpp's KV cache type for both K and V; `nil` is the server's choice.
    var cacheType: String?
    /// llama-server's thinking tokens per reply; -1 is unlimited.
    var reasoningBudget = -1
    /// The saved budget, which a load uses unless another is sent.
    private var savedReasoningBudget = -1

    /// The cache types the web app offers on every GPU backend.
    static let cacheTypes = ["f16", "bf16", "q8_0", "q4_0", "q4_1", "q5_0", "q5_1", "f32"]

    /// The web app's slider ceiling when the model's own context is unknown.
    static let fallbackCeiling = 32768

    /// The largest context a load request may ask for (the server's
    /// MAX_REQUESTABLE_CONTEXT); some models declare far larger windows.
    static let maxContext = 1_048_576

    /// The load request's largest budget.
    static let maxReasoningBudget = 2_147_483_647

    var requestFields: [String: Any] {
        var fields: [String: Any] = ["max_seq_length": contextLength, "cache_type_kv": cacheType ?? NSNull()]
        // Sent only when changed: the server applies the saved one itself.
        if reasoningBudget != savedReasoningBudget { fields["reasoning_budget"] = reasoningBudget }
        return fields
    }

    init(contextLength: Int = 0, cacheType: String? = nil) {
        self.contextLength = contextLength
        self.cacheType = cacheType
    }

    /// What a load with the model's saved settings would use, read from its
    /// saved launch settings the way the server resolves them: under manual
    /// placement with automatic layers only an explicit context counts.
    init(saved: JSONValue) {
        let manualAutoLayers = saved["gpu_memory_mode"].string == "manual" && saved["gpu_layers"].isNull
        let explicit = saved["custom_context_length"].int ?? 0
        let stored = saved["max_seq_length"].int ?? 0
        contextLength = min(max(0, manualAutoLayers ? explicit : (stored > 0 ? stored : explicit)), Self.maxContext)
        cacheType = saved["kv_cache_dtype"].string.flatMap { $0.isEmpty ? nil : $0 }
        savedReasoningBudget = saved["reasoning_budget"].int.map { min(max($0, -1), Self.maxReasoningBudget) } ?? -1
        reasoningBudget = savedReasoningBudget
    }

    /// Context lengths to choose from: powers of two from 2K up to the
    /// model's own context, that context itself, and the current choice,
    /// none above what the server accepts.
    static func contextChoices(ceiling: Int, including current: Int) -> [Int] {
        let ceiling = min(ceiling, maxContext)
        var choices = Set<Int>()
        var size = 2048
        while size < ceiling {
            choices.insert(size)
            size *= 2
        }
        choices.insert(max(ceiling, 2048))
        if current > 0 { choices.insert(min(current, maxContext)) }
        return choices.sorted()
    }

    /// "8K", "256K", "1M", or the plain number when it is not a round size.
    static func label(forContext tokens: Int) -> String {
        if tokens >= 1_048_576, tokens % 1_048_576 == 0 { return "\(tokens / 1_048_576)M" }
        if tokens % 1024 == 0 { return "\(tokens / 1024)K" }
        return tokens.formatted()
    }
}

/// The server's memory estimate for loading a GGUF model with some options.
struct LoadMemoryEstimate: Equatable {
    var totalBytes: Int64
    /// The context the estimate priced; with Auto, the model's own context.
    var contextLength: Int
    /// False when the server would fit the context to memory itself.
    var contextIsPinned: Bool
    /// False when the model file does not say enough to size the KV cache:
    /// the total then leaves the cache out and is only a lower bound.
    var kvEstimable: Bool
    /// The share that lands on the GPU; `nil` from a server that does not say.
    var gpuBytes: Double?
    /// With Auto, the GPU share at the shortest context the loader tries.
    var gpuFloorBytes: Double?
    /// Whether a load still over the GPU at that floor moves layers to the CPU.
    var floorCanOffload: Bool
    /// A tensor override the server could not place, so the GPU share may be off.
    var placementUnmodelled: Bool

    init?(json: JSONValue) {
        guard json["available"].bool == true, let total = json["total_bytes"].double, total > 0 else { return nil }
        totalBytes = Int64(total)
        contextLength = json["n_ctx"].int ?? 0
        contextIsPinned = json["context_is_pinned"].bool ?? true
        // Absent counts as unknown, as in the web app.
        kvEstimable = json["kv_estimable"].bool ?? false
        gpuBytes = json["gpu_bytes"].double
        gpuFloorBytes = json["gpu_floor_bytes"].double
        floorCanOffload = json["floor_can_offload"].bool ?? false
        placementUnmodelled = json["moe_offload_unmodelled"].bool ?? false
    }

    /// The web app's Model panel warning when the load is larger than the
    /// server's GPU memory, or `nil` when it fits or the figures cannot say.
    func gpuWarning(gpuMemoryBytes: Double, autoContext: Bool) -> String? {
        guard kvEstimable, !placementUnmodelled, let gpuBytes, gpuBytes > 0, gpuBytes > gpuMemoryBytes else {
            return nil
        }
        // Auto shrinks the context before it offloads, so only the floor counts.
        if !contextIsPinned, let gpuFloorBytes {
            guard gpuFloorBytes > gpuMemoryBytes else { return nil }
            return floorCanOffload
                ? "Exceeds GPU memory even at the shortest context the loader tries, so some layers will run on the CPU and generation will be slower."
                : "Exceeds GPU memory even at the shortest context the loader tries, and these settings keep layers from moving to the CPU, so loading may fail."
        }
        // An older server prices Auto at the model's full context without a floor.
        return autoContext ? nil : "Exceeds GPU memory. Try Auto context; loading may still fail."
    }
}

extension ChatStore {
    /// The saved context length and KV cache type a load of this model would
    /// use. Auto and the server's cache type when nothing is saved or the
    /// settings cannot be read.
    func savedLoadOptions(for model: LocalModel, variant: String?) async -> LoadOptions {
        var query = [URLQueryItem(name: "model_id", value: model.loadID)]
        if let variant { query.append(URLQueryItem(name: "gguf_variant", value: variant)) }
        guard let json = try? await api.send(
            "GET", "/api/settings/openai-auto-switch/overrides", query: query, timeout: 20
        ) else { return LoadOptions() }
        return LoadOptions(saved: json["resolved"])
    }

    /// What loading the model with these options would take, as the web app
    /// shows it; `nil` when the server cannot size the model.
    func memoryEstimate(for model: LocalModel, variant: String?, options: LoadOptions) async -> LoadMemoryEstimate? {
        let body: [String: Any] = [
            "model_path": model.loadID,
            "gguf_variant": variant ?? NSNull(),
            "n_ctx": options.contextLength > 0 ? options.contextLength : NSNull(),
            "cache_type_kv": options.cacheType ?? NSNull(),
        ]
        guard let json = try? await api.send("POST", "/api/inference/estimate-memory", body: body, timeout: 30) else {
            return nil
        }
        return LoadMemoryEstimate(json: json)
    }

    /// The server's total dedicated GPU memory in bytes, from the GPUs
    /// llama.cpp loads GGUF models on. `nil` when there is no GPU, a size is
    /// unknown, or a GPU shares system memory (Apple, APUs), where a GPU
    /// figure says nothing about fit.
    func gpuMemoryTotal() async -> Double? {
        guard let json = try? await api.send("GET", "/api/system", timeout: 20),
              json["device_backend"].string != "mlx" else { return nil }
        let gpu = json["inference_gpu"].isNull ? json["gpu"] : json["inference_gpu"]
        let devices = gpu["devices"].array.filter { $0["no_llama_kernels"].bool != true }
        guard gpu["available"].bool == true, !devices.isEmpty else { return nil }
        var totalGB = 0.0
        for device in devices {
            guard device["shared_memory"].bool != true, device["unified_memory"].bool != true,
                  let size = device["memory_total_gb"].double, size.isFinite, size > 0 else { return nil }
            totalGB += size
        }
        return totalGB * 1_073_741_824
    }
}
