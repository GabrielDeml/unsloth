// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// The answering model changed between two replies: the caption the web
/// app shows above the question the new model answered.
struct ModelSwitch: Equatable {
    var from: String
    var to: String
}

/// Notes between turns of the open chat that are not messages: a change of
/// model, a question a scheduled task sent, and where a fork's copied
/// history ends.
extension ChatStore {
    /// Model changes on the branch on screen, by the id of the question
    /// whose reply came from the new model. Replies with no recorded model
    /// are skipped, as in the web app.
    var modelSwitches: [String: ModelSwitch] {
        var switches: [String: ModelSwitch] = [:]
        var previous: ModelStamp?
        var prompt: String?
        for message in messages {
            if message.role == .user {
                prompt = message.id
                continue
            }
            guard message.role == .assistant, let stamp = message.modelStamp else { continue }
            if let previous, let prompt, !Self.sameModel(previous, stamp) {
                switches[prompt] = modelSwitch(from: previous, to: stamp)
            }
            previous = stamp
            prompt = nil
        }
        return switches
    }

    /// Questions a scheduled task sent, on the branch on screen: marked
    /// themselves, or answered by a reply that is, as in the web app.
    var scheduledTaskPrompts: Set<String> {
        var prompts = Set<String>()
        for (index, message) in messages.enumerated() where message.role == .user {
            let next = messages.indices.contains(index + 1) ? messages[index + 1] : nil
            if message.scheduledTaskID != nil || (next?.role == .assistant && next?.scheduledTaskID != nil) {
                prompts.insert(message.id)
            }
        }
        return prompts
    }

    private static func sameModel(_ a: ModelStamp, _ b: ModelStamp) -> Bool {
        guard a.modelID == b.modelID else { return false }
        guard let left = a.ggufVariant, let right = b.ggufVariant else { return true }
        return left.lowercased() == right.lowercased()
    }

    /// Both sides named as the web app names them: the quantization only
    /// when the model is the same, and the provider only when the names match.
    private func modelSwitch(from: ModelStamp, to: ModelStamp) -> ModelSwitch {
        func name(_ stamp: ModelStamp, other: ModelStamp) -> String {
            let name = stamp.external?.modelID ?? stamp.label
                ?? models.first { $0.loadID == stamp.modelID }?.displayName
                ?? LocalModel.shortName(stamp.modelID)
            guard stamp.modelID == other.modelID, let variant = stamp.ggufVariant else { return name }
            return "\(name) \(variant)"
        }
        func provider(_ stamp: ModelStamp) -> String {
            guard let external = stamp.external else {
                return stamp.providerType == OnDeviceModels.providerType ? stamp.providerName ?? "On device" : "Local model"
            }
            return connections.first { $0.id == external.providerID }?.name
                ?? stamp.providerName ?? stamp.providerType ?? "External provider"
        }
        let fromName = name(from, other: to)
        let toName = name(to, other: from)
        guard fromName == toName, provider(from) != provider(to) else { return ModelSwitch(from: fromName, to: toName) }
        return ModelSwitch(from: "\(fromName) (\(provider(from)))", to: "\(toName) (\(provider(to)))")
    }

    /// The message a fork's divider follows: the last message on screen that
    /// the fork copied from its source. Editing a copied question branches
    /// off the copy, so the divider moves up to where the two still agree.
    var forkAnchorID: String? {
        guard let boundary = currentThread?.forkBoundaryMessageID, records[boundary] != nil else { return nil }
        var inherited = Set<String>()
        var cursor: String? = boundary
        // Stops on a repeat too, so a broken chain cannot loop.
        while let id = cursor, inherited.insert(id).inserted {
            cursor = records[id]?.parentID
        }
        var anchor: String?
        for message in messages {
            guard inherited.contains(message.id) else { break }
            if !message.isHiddenRoleplayTurn { anchor = message.id }
        }
        return anchor
    }

    /// The chat the open one was forked from, while it is in the chat list.
    var forkSource: ChatThread? {
        guard let id = currentThread?.forkedFromThreadID, !deletedThreadIDs.contains(id) else { return nil }
        return threads.first { $0.id == id }
    }
}
