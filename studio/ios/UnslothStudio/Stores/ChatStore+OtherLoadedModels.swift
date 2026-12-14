// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A model the server holds in memory outside chat, as the web app's
/// loaded-models panel lists it (`loaded-models-sources.ts`): the image or
/// video model, a dictation engine's model, or the documents' embedding model.
struct OtherLoadedModel: Identifiable, Equatable {
    enum Kind: String {
        case image, video, stt, embedding
    }

    var kind: Kind
    /// What the server names it, checked again before an unload.
    var name: String
    var label: String?
    var detail: String
    /// The dictation engine of an `stt` row.
    var engine: String?

    var id: String {
        switch kind {
        case .stt: return "stt:\(engine ?? "")"
        case .embedding: return "embedding:rag"
        default: return "\(kind.rawValue):\(name)"
        }
    }

    var kindLabel: String {
        switch kind {
        case .image: return "Image"
        case .video: return "Video"
        case .stt: return "Dictation"
        case .embedding: return "Embeddings"
        }
    }

    /// The last two parts of a path or repo id.
    var title: String {
        var normalized = label ?? name
        while normalized.hasSuffix("/") || normalized.hasSuffix("\\") { normalized.removeLast() }
        let parts = normalized.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        return parts.count <= 2 ? normalized : parts.suffix(2).joined(separator: "/")
    }

    // MARK: Reading the runtimes

    static func image(_ status: JSONValue) -> OtherLoadedModel? {
        guard status["loaded"].bool == true, let repo = status["repo_id"].string, !repo.isEmpty else { return nil }
        let isGGUF = status["model_kind"].string == "gguf" || status["dtype"].string?.lowercased() == "gguf"
            || !(status["gguf_variant"].string ?? "").isEmpty
        let detail = joined(
            status["family"].string,
            isGGUF && status["transformer_quant"].string == nil ? "GGUF" : nil,
            precision(status["transformer_quant"].string) ?? precision(status["gguf_variant"].string)
                ?? precision(status["dtype"].string),
            quantBackend(status["transformer_quant_backend"].string),
            status["device"].string
        )
        return OtherLoadedModel(kind: .image, name: repo, label: status["display_repo_id"].string, detail: detail)
    }

    static func video(_ status: JSONValue) -> OtherLoadedModel? {
        guard status["loaded"].bool == true, let repo = status["repo_id"].string, !repo.isEmpty else { return nil }
        let isGGUF = status["model_kind"].string == "gguf" || !(status["gguf_variant"].string ?? "").isEmpty
        let detail = joined(
            status["family"].string,
            isGGUF ? "GGUF" : nil,
            precision(status["gguf_variant"].string) ?? precision(status["transformer_quant"].string)
                ?? precision(status["dtype"].string),
            quantBackend(status["transformer_quant_backend"].string),
            status["device"].string
        )
        return OtherLoadedModel(kind: .video, name: repo, label: status["display_repo_id"].string, detail: detail)
    }

    private static let sttEngines = [
        ("transformers", "Transformers"), ("mtmd", "llama.cpp"), ("gguf", "whisper.cpp"), ("audiocpp", "GGUF"),
    ]

    /// One engine's part of the dictation status; an older server reports
    /// the Transformers engine at the top level.
    static func sttEngine(_ status: JSONValue, _ engine: String) -> JSONValue {
        if status[engine].object != nil { return status[engine] }
        guard engine == "transformers" else { return .null }
        return .object(["loaded_model": status["loaded_model"], "device": status["device"]])
    }

    static func dictation(_ status: JSONValue) -> [OtherLoadedModel] {
        sttEngines.compactMap { engine, engineLabel in
            let block = sttEngine(status, engine)
            guard let model = block["loaded_model"].string, !model.isEmpty else { return nil }
            let device = block["device"].string
            let shownDevice = engine == "audiocpp" && device?.hasPrefix("audio.cpp") == true ? nil : device
            return OtherLoadedModel(
                kind: .stt, name: model, detail: joined(engineLabel, shownDevice), engine: engine
            )
        }
    }

    static func embedding(_ status: JSONValue) -> OtherLoadedModel? {
        guard (status["backend_loaded"].bool ?? status["loaded"].bool) == true else { return nil }
        return OtherLoadedModel(kind: .embedding, name: embeddingName(status), detail: "Documents")
    }

    static func embeddingName(_ status: JSONValue) -> String {
        let model = status["loaded"].bool == true ? status["embedding_model"].string ?? "" : ""
        return model.isEmpty ? "Embedding model" : model
    }

    /// The known parts, each once.
    private static func joined(_ parts: String?...) -> String {
        var seen = Set<String>()
        return parts.compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .joined(separator: " · ")
    }

    private static func precision(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value != "none" else { return nil }
        return ["bfloat16": "BF16", "float16": "FP16", "float32": "FP32"][value] ?? value.uppercased()
    }

    private static func quantBackend(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return ["flashinfer": "FlashInfer", "torchao": "torchao"][value.lowercased()] ?? value
    }
}

extension ChatStore {
    /// Every image, video, dictation and embedding model the server holds.
    /// A runtime that cannot be read lists none; the embedding status is
    /// the server owner's only.
    func otherLoadedModels() async -> [OtherLoadedModel] {
        async let image = try? api.send("GET", "/api/inference/images/status", timeout: 20)
        async let video = try? api.send("GET", "/api/inference/video/status", timeout: 20)
        async let stt = try? api.send("GET", "/api/inference/audio/stt/status", timeout: 20)
        async let embedding = try? api.send("GET", "/api/settings/embedding-model", timeout: 20)
        let (images, videos, dictation, documents) = await (image, video, stt, embedding)
        return [images.flatMap(OtherLoadedModel.image), videos.flatMap(OtherLoadedModel.video)].compactMap { $0 }
            + (dictation.map(OtherLoadedModel.dictation) ?? [])
            + [documents.flatMap(OtherLoadedModel.embedding)].compactMap { $0 }
    }

    /// Unloads one of them after checking the server still holds it, as the
    /// web app's eject does: those unloads free whatever is loaded. Returns
    /// a message when it was not unloaded as asked.
    func unloadOtherModel(_ model: OtherLoadedModel) async -> String? {
        do {
            let resident: String?
            let unload: () async throws -> String?
            switch model.kind {
            case .image, .video:
                let path = "/api/inference/\(model.kind == .image ? "images" : "video")"
                let before = try await api.send("GET", path + "/status", timeout: 20)
                resident = before["loaded"].bool == true ? before["repo_id"].string : nil
                unload = {
                    let after = try await self.api.send("POST", path + "/unload", timeout: 120)
                    return after["loaded"].bool == true ? after["repo_id"].string ?? model.name : nil
                }
            case .embedding:
                let before = try await api.send("GET", "/api/settings/embedding-model", timeout: 20)
                let loaded = (before["backend_loaded"].bool ?? before["loaded"].bool) == true
                resident = loaded ? OtherLoadedModel.embeddingName(before) : nil
                unload = {
                    try await self.api.send("POST", "/api/settings/embedding-model/unload", timeout: 120)
                    let after = try await self.api.send("GET", "/api/settings/embedding-model", timeout: 20)
                    return (after["backend_loaded"].bool ?? after["loaded"].bool) == true ? model.name : nil
                }
            case .stt:
                let engine = model.engine ?? "transformers"
                let read = { try await self.api.send("GET", "/api/inference/audio/stt/status", timeout: 20) }
                resident = OtherLoadedModel.sttEngine(try await read(), engine)["loaded_model"].string
                unload = {
                    try await self.api.send(
                        "POST", "/api/inference/audio/stt/unload",
                        query: [URLQueryItem(name: "engine", value: engine), URLQueryItem(name: "model", value: resident)],
                        timeout: 120
                    )
                    return OtherLoadedModel.sttEngine(try await read(), engine)["loaded_model"].string
                }
            }
            guard let resident, !resident.isEmpty else { return nil }
            let same = model.kind == .embedding ? resident == model.name : Self.sameModel(resident, model.name)
            guard same else {
                return "\(model.title) is no longer loaded. “\(resident)” took its place and was left alone."
            }
            if let still = try await unload(), !still.isEmpty {
                return "“\(still)” was loaded while unloading, so it is still using memory. Unload again to release it."
            }
            if model.kind == .image || model.kind == .video { await refreshMediaModels() }
            return nil
        } catch {
            return report(error)
        }
    }
}
