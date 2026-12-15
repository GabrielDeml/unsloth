// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

extension ChatStore {
    /// A `/v1/chat/completions` stream, answered on this device when the
    /// request is for a model here (`OnDeviceModels`).
    func completionEvents(_ payload: [String: Any], headers: [String: String] = [:]) -> AsyncThrowingStream<ServerSentEvent, Error> {
        OnDeviceModels.answers(payload)
            ? OnDeviceModels.events(payload: payload)
            : api.events("/v1/chat/completions", body: payload, headers: headers)
    }

    /// Chats with a model on this device from now on, as `select` does for
    /// a connection's model.
    func useOnDeviceModel(_ model: CloudModel) {
        guard OnDeviceModels.availableModel(id: model.id) != nil else { return }
        stop()
        selectCloudModel(model)
        if let entry = LlamaCatalog.model(id: model.id) {
            LlamaOnDeviceEngine.prepare(entry, file: OnDeviceLibrary.fileURL(entry))
        }
        Haptics.success()
        if let currentThreadID { rememberModel(inThread: currentThreadID) }
    }

    /// Why the chosen model on this device cannot answer now.
    var onDeviceProblem: String? { OnDeviceModels.problem(for: cloudModel) }
}
