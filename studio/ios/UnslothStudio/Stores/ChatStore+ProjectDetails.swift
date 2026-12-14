// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation
import UniformTypeIdentifiers

/// A file in a project's Sources (`GET /api/rag/projects/{id}/documents`).
struct ProjectSource: Identifiable, Equatable {
    let id: String
    let filename: String
    let status: String
    /// Why indexing failed.
    let error: String?
    /// Set for a file a source folder keeps in sync; only the folder manages it.
    let linkedFolderID: String?

    init?(json: JSONValue) {
        guard let id = json["id"].string, !id.isEmpty else { return nil }
        self.id = id
        filename = json["filename"].string ?? "Document"
        status = json["status"].string ?? "completed"
        error = json["error"].string
        linkedFolderID = json["linkedFolderId"].string
    }

    var isIndexing: Bool { status == "pending" || status == "running" }
    var failed: Bool { status == "failed" }
}

/// A project's details as the web app's Edit project dialog and Sources tab
/// handle them: its instructions, and the files its chats search.
extension ChatStore {
    private struct SourceRefusal: LocalizedError {
        let errorDescription: String?
    }

    /// The project's saved instructions.
    func projectInstructions(_ projectID: String) async throws -> String {
        let json = try await api.send("GET", "/api/chat/projects/\(Self.pathComponent(projectID))", timeout: 20)
        return json["instructions"].string ?? ""
    }

    /// Saves instructions as the web app does: trimmed, with the edit time.
    func saveProjectInstructions(_ text: String, of projectID: String) async throws {
        let session = self.session
        let instructions = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try await api.send(
            "PATCH", "/api/chat/projects/\(Self.pathComponent(projectID))",
            body: ["instructions": instructions, "updatedAt": Date().milliseconds], timeout: 20
        )
        guard session == self.session else { return }
        // The next reply in the project uses them without waiting for a read.
        settingsWrites.instructions.projects[projectID, default: ProjectContext()].instructions = instructions
        await loadProjects()
    }

    /// The project's sources, with the names of the folders that keep some
    /// of them in sync. Failed files are included; the web app lists them
    /// only to say why they failed.
    func projectSources(_ projectID: String) async throws -> (sources: [ProjectSource], folders: [String: String]) {
        let session = self.session
        let path = Self.pathComponent(projectID)
        let json = try await api.send("GET", "/api/rag/projects/\(path)/documents", timeout: 20)
        let sources = json["documents"].array.compactMap(ProjectSource.init(json:))
        var folders: [String: String] = [:]
        if sources.contains(where: { $0.linkedFolderID != nil }),
           let listed = try? await api.send(
               "GET", "/api/rag/linked-folders",
               query: [URLQueryItem(name: "scope_type", value: "project"), URLQueryItem(name: "scope_id", value: projectID)],
               timeout: 20
           ) {
            for folder in listed["linkedFolders"].array {
                if let id = folder["id"].string, let name = folder["displayName"].string { folders[id] = name }
            }
        }
        if session == self.session {
            settingsWrites.instructions.projects[projectID, default: ProjectContext()].hasSources =
                sources.contains { !$0.failed }
            projectSourcesReads += 1
        }
        return (sources, folders)
    }

    /// Adds a picked file to the project's sources with the web app's upload,
    /// checked first against the types and size the server takes. Returns
    /// the new document's id.
    func addProjectSource(_ url: URL, to projectID: String) async throws -> String? {
        try await addSource(url, at: "/api/rag/projects/\(Self.pathComponent(projectID))/documents")
    }

    /// Uploads a picked file to a document route (a project's or a chat's),
    /// checked as `addProjectSource` describes.
    func addSource(_ url: URL, at path: String) async throws -> String? {
        let name = url.lastPathComponent
        guard DocumentText.serverReads(name) || Self.mediaSourceExtensions.contains(url.pathExtension.lowercased()) else {
            throw SourceRefusal(errorDescription: "This type of file can't be added.")
        }
        let contentType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let form = FileUploadForm(fileName: name, contentType: contentType)
        let body = try await Self.readSource(url, form: form, limit: AttachmentLimits.documentBytes)
        let json = try await api.send(
            "POST", path, body: body,
            contentType: "multipart/form-data; boundary=\(form.boundary)", timeout: 600
        )
        return json["documentId"].string
    }

    func removeProjectSource(_ sourceID: String) async throws {
        try await api.send("DELETE", "/api/rag/documents/\(Self.pathComponent(sourceID))", timeout: 20)
    }

    /// Pictures and videos a project's sources take beyond the server's
    /// document types (`MEDIA_SOURCE_EXTS` in the backend's RAG config).
    private static let mediaSourceExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "mp4", "mov", "webm", "mkv", "m4v"]

    /// Reads a picked file straight into the form's body, downloading it
    /// first if it is in iCloud.
    nonisolated static func readSource(_ url: URL, form: FileUploadForm, limit: Int) async throws -> Data {
        let result: Result<Data, SourceRefusal> = await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let unreadable = SourceRefusal(errorDescription: "The file couldn't be opened.")
            let tooLarge = SourceRefusal(
                errorDescription: "It is over the \(AttachmentLimits.megabytes(limit)) MB upload limit."
            )
            var result = Result<Data, SourceRefusal>.failure(unreadable)
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
                let size = (try? readable.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size <= limit else {
                    result = .failure(tooLarge)
                    return
                }
                guard let handle = try? FileHandle(forReadingFrom: readable) else { return }
                defer { try? handle.close() }
                var data = Data(capacity: form.head.count + size + form.tail.count)
                data.append(form.head)
                do {
                    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                        data.append(chunk)
                        guard data.count - form.head.count <= limit else {
                            result = .failure(tooLarge)
                            return
                        }
                    }
                } catch {
                    return
                }
                data.append(form.tail)
                result = .success(data)
            }
            return result
        }.value
        return try result.get()
    }
}
