// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// Documents a search cited, fetched to open in Quick Look and kept in the
/// temporary folder only while they are open.
@MainActor
enum KnowledgeDocumentDownloads {
    private static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("KnowledgeDocuments", isDirectory: true)
    private static var clearedLeftovers = false

    /// Fetches the document's original file through the short-lived link
    /// the server signs for it, as the web app does. Quick Look cannot open
    /// a PDF at a page, so the cited page goes in the file's name, which is
    /// its title there. Nil when it could not be fetched, which the chat's
    /// banner explains, or when cancelled.
    static func open(_ source: KnowledgeSource, page: Int?, for chat: ChatStore) async -> URL? {
        guard let documentID = source.documentID else { return nil }
        let session = chat.session
        // A linked folder's document is named by its path in that folder.
        let name = source.filename.split(separator: "/").last.map(String.init) ?? source.filename
        do {
            let minted = try await chat.api.send(
                "GET", "/api/rag/documents/\(ChatStore.pathComponent(documentID))/file-url", timeout: 20
            )
            guard let link = minted["url"].string, let signed = URLComponents(string: link) else {
                throw APIError.invalidResponse
            }
            let data: Data
            do {
                data = try await chat.api.data(signed.percentEncodedPath, query: signed.queryItems ?? [], timeout: 120)
            } catch APIError.sessionExpired {
                // The signed link carries no session, so its 401 is about
                // the link, not a reason to sign out.
                throw APIError.server(status: 401, message: "The server refused the link to it. Try again.")
            }
            try Task.checkCancellation()
            let url = try await store(data, named: fileName(name, page: page))
            guard !Task.isCancelled, chat.session == session else {
                discard(url)
                return nil
            }
            return url
        } catch APIError.server(404, let message) {
            guard chat.session == session else { return nil }
            // The routes' own 404s name the document's file; any other 404
            // means the route itself is missing.
            chat.banner = message.hasPrefix("Document file")
                ? "\(name) is no longer on the server."
                : "This server can't send documents to the app. Open \(name) in Full Studio."
        } catch {
            guard !Task.isCancelled, chat.session == session else { return nil }
            chat.report(error, prefix: "Couldn't open \(name). ")
        }
        return nil
    }

    /// "report (p.3).pdf" for a cited page, else the name as is.
    private static func fileName(_ name: String, page: Int?) -> String {
        guard let page else { return name }
        let file = name as NSString
        let stem = file.deletingPathExtension.isEmpty ? name : file.deletingPathExtension
        let ext = file.pathExtension
        return "\(stem) (p.\(page))" + (ext.isEmpty ? "" : ".\(ext)")
    }

    /// Writes `data` into a folder of its own, under `name`.
    private static func store(_ data: Data, named name: String) async throws -> URL {
        // Files a previous run left open when the app was closed.
        if !clearedLeftovers {
            clearedLeftovers = true
            try? FileManager.default.removeItem(at: folder)
        }
        let target = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(name)
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: target, options: .atomic)
        }.value
        return target
    }

    static func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    /// Removes every fetched document, including one whose preview was
    /// closed for it when the chat went away.
    static func discardAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}
