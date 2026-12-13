// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// A file a tool call created in the chat's sandbox on the server.
struct SandboxFile: Hashable, Identifiable {
    /// The sandbox the call ran in.
    var session: String
    /// The file's path inside the sandbox, as the call's result names it.
    var path: String
    var size: Int64?

    var id: String { "\(session)/\(path)" }

    /// The last part of the path, safe to use as a local file name.
    var fileName: String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty || name == "." || name == ".." ? "file" : name
    }
}

extension ToolCall {
    /// Files the call created, as the result in the server's sandbox shape
    /// lists them. The web app shows the same list under its card.
    var createdFiles: [SandboxFile] {
        guard ToolEnvelope.sandboxFileTools.contains(name), let object = resultObject,
              object["text"].string != nil, let session = object["sessionId"].string, !session.isEmpty,
              case .array = object["images"] else { return [] }
        var seen = Set<String>()
        return object["files"].array.compactMap { entry in
            guard let path = entry["name"].string, !path.isEmpty, seen.insert(path).inserted else { return nil }
            let size = entry["size"].double.flatMap { $0 >= 0 && $0 < 1e15 ? Int64($0) : nil }
            return SandboxFile(session: session, path: path, size: size)
        }
    }
}
