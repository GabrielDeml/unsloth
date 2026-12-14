// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// A project's instructions and sources, as the web app's Edit project
/// dialog and Sources tab show them.
struct ProjectDetailsSheet: View {
    let project: ChatProject

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    /// The saved instructions; nil until read.
    @State private var saved: String?
    @State private var instructions = ""
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var saving = false

    @State private var sources: [ProjectSource] = []
    @State private var folderNames: [String: String] = [:]
    @State private var sourcesLoaded = false
    /// Why the list can't be shown.
    @State private var sourcesError: String?
    @State private var sourcesNotice: String?
    /// The names of the files being added.
    @State private var adding: [String] = []
    /// Files added here, so one that fails to index says why.
    @State private var added: Set<String> = []
    /// Numbers list reads, so an older one that ends later is not shown.
    @State private var reads = 0
    @State private var picking = false

    private var chat: ChatStore { app.chat }

    private var dirty: Bool {
        guard let saved else { return false }
        return instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            != saved.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var indexing: Bool { sources.contains(where: \.isIndexing) }

    var body: some View {
        NavigationStack {
            Form {
                if let saveError {
                    Label(saveError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.destructive)
                }
                Section {
                    if saved != nil {
                        TextField("How should the model answer in this project?", text: $instructions, axis: .vertical)
                            .lineLimit(4...)
                            .disabled(saving)
                    } else if let loadError {
                        Text(loadError)
                            .font(.footnote)
                            .foregroundStyle(Theme.mutedForeground)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }
                } header: {
                    Text("Instructions")
                } footer: {
                    Text("Sent with every chat in this project, ahead of the conversation.")
                }
                sourcesSection
            }
            .navigationTitle(project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save", action: save)
                        .disabled(saved == nil || saving)
                }
            }
        }
        .interactiveDismissDisabled(dirty || saving)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): add(urls)
            case .failure: sourcesNotice = "Couldn't open that file. Try choosing it again."
            }
        }
        .task { await loadInstructions() }
        .task { await loadSources() }
        // While a file is being indexed, its status is read again, as the web app follows the job.
        .task(id: indexing) {
            while indexing, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                await loadSources()
            }
        }
    }

    @ViewBuilder
    private var sourcesSection: some View {
        Section {
            if let sourcesError {
                Text(sourcesError)
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
            } else if !sourcesLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else {
                // A source folder can hold thousands of files, so it is one row, as in the web app.
                ForEach(folderRows, id: \.id) { folder in
                    sourceRow(
                        name: "\(folderNames[folder.id] ?? "Linked folder") · \(folder.count) file\(folder.count == 1 ? "" : "s")",
                        systemImage: "folder",
                        indexing: folder.indexing
                    )
                }
                ForEach(sources.filter { $0.linkedFolderID == nil }) { source in
                    sourceRow(name: source.filename, systemImage: "doc", indexing: source.isIndexing)
                        .swipeActions {
                            Button("Remove", role: .destructive) { remove(source) }
                        }
                }
                ForEach(Array(adding.enumerated()), id: \.offset) { _, name in
                    sourceRow(name: name, systemImage: "doc", indexing: true)
                }
                if sources.isEmpty && adding.isEmpty {
                    Text("Add documents, spreadsheets, slides, e-books, email, text, code, images or videos. Every chat in this project can use them.")
                        .font(.footnote)
                        .foregroundStyle(Theme.mutedForeground)
                }
                Button {
                    sourcesNotice = nil
                    picking = true
                } label: {
                    Label("Add sources", systemImage: "plus")
                }
            }
        } header: {
            Text("Sources")
        } footer: {
            if let sourcesNotice {
                Text(sourcesNotice)
                    .foregroundStyle(Theme.destructive)
            }
        }
    }

    private func sourceRow(name: String, systemImage: String, indexing: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(Theme.iconForeground)
                .accessibilityHidden(true)
            Text(name)
                .font(.subheadline)
                .foregroundStyle(Theme.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if indexing {
                ProgressView()
                    .accessibilityLabel("Indexing")
            }
        }
    }

    private var folderRows: [(id: String, count: Int, indexing: Bool)] {
        var order: [String] = []
        var counts: [String: (count: Int, indexing: Bool)] = [:]
        for source in sources {
            guard let folder = source.linkedFolderID else { continue }
            if counts[folder] == nil { order.append(folder) }
            let previous = counts[folder] ?? (0, false)
            counts[folder] = (previous.count + 1, previous.indexing || source.isIndexing)
        }
        return order.map { (id: $0, count: counts[$0]?.count ?? 0, indexing: counts[$0]?.indexing ?? false) }
    }

    private func loadInstructions() async {
        do {
            let text = try await chat.projectInstructions(project.id)
            saved = text
            instructions = text
        } catch is CancellationError {
        } catch {
            loadError = "Couldn't load the instructions. \(error.localizedDescription)"
        }
    }

    private func loadSources() async {
        reads += 1
        let ticket = reads
        do {
            let read = try await chat.projectSources(project.id)
            guard ticket == reads else { return }
            // Failed files are hidden, as in the web app; one this sheet was
            // following says why instead of just vanishing.
            let following = added.union(sources.map(\.id))
            let failed = read.sources.filter { $0.failed && following.contains($0.id) }
            if !failed.isEmpty {
                added.subtract(failed.map(\.id))
                let notes = failed.map { "Couldn't index \($0.filename)." + ($0.error.map { " \($0)" } ?? "") }
                sourcesNotice = ([sourcesNotice].compactMap { $0 } + notes).joined(separator: "\n")
            }
            sources = read.sources.filter { !$0.failed }
            folderNames = read.folders
            sourcesLoaded = true
        } catch is CancellationError {
        } catch APIError.server(404, let message) where !sourcesLoaded && message != "Project not found" {
            sourcesError = "This server can't list a project's sources."
        } catch {
            guard ticket == reads else { return }
            // A failed re-read keeps the list on screen.
            if !sourcesLoaded { sourcesError = "Couldn't load the sources. \(error.localizedDescription)" }
        }
    }

    private func save() {
        guard dirty else {
            dismiss()
            return
        }
        saving = true
        saveError = nil
        Task {
            do {
                try await chat.saveProjectInstructions(instructions, of: project.id)
                dismiss()
            } catch {
                saveError = "Couldn't save the project. \(error.localizedDescription)"
            }
            saving = false
        }
    }

    private func add(_ urls: [URL]) {
        let names = urls.map(\.lastPathComponent)
        adding += names
        Task {
            var failures: [String] = []
            for (url, name) in zip(urls, names) {
                do {
                    if let id = try await chat.addProjectSource(url, to: project.id) { added.insert(id) }
                } catch {
                    failures.append("Couldn't add \(name). \(error.localizedDescription)")
                }
                // Listed by the server once it has it.
                await loadSources()
                if let index = adding.firstIndex(of: name) { adding.remove(at: index) }
            }
            if !failures.isEmpty {
                sourcesNotice = ([sourcesNotice].compactMap { $0 } + failures).joined(separator: "\n")
            }
        }
    }

    /// Removed at once, as the web app's remove button does, and put back if
    /// the server refuses.
    private func remove(_ source: ProjectSource) {
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources.remove(at: index)
        added.remove(source.id)
        Task {
            do {
                try await chat.removeProjectSource(source.id)
            } catch {
                // Back at once, in case the list can't be read either.
                if !sources.contains(where: { $0.id == source.id }) {
                    sources.insert(source, at: min(index, sources.count))
                }
                sourcesNotice = "Couldn't remove \(source.filename). \(error.localizedDescription)"
            }
            await loadSources()
        }
    }
}
