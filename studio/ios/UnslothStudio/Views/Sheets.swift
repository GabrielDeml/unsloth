// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

// MARK: - Model picker

/// Chooses what answers: a model on the server (loading it if needed) or a
/// cloud model from one of the server's saved connections.
struct ModelPickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openChatSettings) private var openChatSettings

    @State private var query = ""
    @State private var isRefreshing = false
    @State private var variantChoice: VariantChoice?
    @State private var resolvingVariants: String?
    @State private var optionsModel: LocalModel?
    @State private var infoModel: CloudModelChoice?
    @State private var showsContextDetails = false
    /// Image, video, dictation and embedding models in memory on the server.
    @State private var otherModels: [OtherLoadedModel] = []
    @State private var unloadingOther: String?
    /// "Keep multiple models loaded" while it is being saved.
    @State private var savingKeepsLoaded: Bool?
    /// Shown inside the sheet: the chat screen's banner is hidden behind it.
    @State private var failure: String?

    private struct VariantChoice: Identifiable {
        let model: LocalModel
        let variants: [GGUFVariant]
        var id: String { model.id }
    }

    private struct CloudModelChoice: Identifiable {
        let model: String
        let connection: ProviderConnection
        var id: String { CloudModel.threadModelID(providerID: connection.id, modelID: model) }
    }

    private var chat: ChatStore { app.chat }

    private static let failureID = "failure"

    private var needle: String { query.trimmingCharacters(in: .whitespaces) }

    private var filtered: [LocalModel] {
        guard !needle.isEmpty else { return chat.models }
        return chat.models.filter {
            $0.displayName.localizedCaseInsensitiveContains(needle)
                || $0.loadID.localizedCaseInsensitiveContains(needle)
        }
    }

    /// Connections with the models that match the search, favorites left
    /// to their own section.
    private var cloudSections: [(connection: ProviderConnection, models: [String])] {
        chat.connections.compactMap { connection in
            let models = (needle.isEmpty || connection.name.localizedCaseInsensitiveContains(needle)
                ? connection.models
                : connection.models.filter { $0.localizedCaseInsensitiveContains(needle) })
                .filter { !chat.isFavorite($0, in: connection) }
            return models.isEmpty ? nil : (connection, models)
        }
    }

    /// Starred models on the server that match the search, in the order
    /// they were starred.
    private var favoriteModels: [LocalModel] {
        guard let favorites = chat.modelFavorites else { return [] }
        return filtered.enumerated()
            .compactMap { index, model in favorites.rank(of: model.loadID).map { (model, $0, index) } }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
            .map(\.0)
    }

    /// Starred models of the connections that still offer them.
    private var favoriteCloudModels: [(id: String, connection: ProviderConnection, model: String)] {
        guard let favorites = chat.modelFavorites else { return [] }
        return favorites.connected.compactMap { id in
            guard let target = CloudModel.parseThreadModelID(id),
                  let connection = chat.connections.first(where: {
                      $0.id == target.providerID && $0.models.contains(target.modelID)
                  }),
                  needle.isEmpty || connection.name.localizedCaseInsensitiveContains(needle)
                      || target.modelID.localizedCaseInsensitiveContains(needle) else { return nil }
            return (id, connection, target.modelID)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                if let failure {
                    Section {
                        Label {
                            Text(failure)
                                .font(.subheadline)
                                .foregroundStyle(Theme.foreground)
                        } icon: {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(Theme.destructive)
                        }
                    }
                    .id(Self.failureID)
                }

                if let progress = chat.loadProgress {
                    Section {
                        LoadProgressRow(progress: progress)
                        Button(role: .destructive) {
                            failure = nil
                            Haptics.tap()
                            Task { failure = await chat.cancelLoad() }
                        } label: {
                            Text(progress.isCancelling ? "Stopping…" : "Cancel loading")
                        }
                        .disabled(progress.isCancelling)
                    }
                } else {
                    currentSection
                }

                if !otherModels.isEmpty {
                    otherModelsSection
                }

                let favorites = favoriteModels
                let favoriteCloud = favoriteCloudModels
                if !favorites.isEmpty || !favoriteCloud.isEmpty {
                    Section("Favorites") {
                        ForEach(favorites) { model in
                            localRow(model)
                        }
                        ForEach(favoriteCloud, id: \.id) { favorite in
                            cloudRow(favorite.model, in: favorite.connection, showsConnection: true)
                        }
                    }
                }

                if OnDeviceModelSection.shows(matching: needle) {
                    OnDeviceModelSection(needle: needle) { model in
                        failure = nil
                        chat.useOnDeviceModel(model)
                        dismiss()
                    }
                }

                let local = filtered.filter { !$0.isFineTuned && !chat.isFavorite($0) }
                let fineTuned = filtered.filter { $0.isFineTuned && !chat.isFavorite($0) }
                // A search that matches nothing here leaves the section out.
                if needle.isEmpty || !local.isEmpty {
                    Section {
                        if needle.isEmpty, let keeps = chat.keepsModelsLoaded {
                            keepsLoadedToggle(keeps)
                        }
                        if !chat.models.contains(where: { !$0.isFineTuned }) {
                            Text(isRefreshing ? "Looking for models…" : "No chat models are downloaded on this server yet. Download one from Unsloth Studio on your computer.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.mutedForeground)
                        }
                        ForEach(local) { model in
                            localRow(model)
                        }
                    } header: {
                        Text("On this server")
                    } footer: {
                        if let description = keepsLoadedDescription {
                            Text(description)
                        } else if !chat.models.isEmpty {
                            Text("Loading a model replaces the one currently in memory on the server.")
                        }
                    }
                } else if fineTuned.isEmpty, cloudSections.isEmpty, favorites.isEmpty, favoriteCloud.isEmpty,
                          !OnDeviceModelSection.shows(matching: needle) {
                    Section {
                        Text("No models match “\(needle)”.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }

                if !fineTuned.isEmpty {
                    Section("Fine-tuned in Studio") {
                        ForEach(fineTuned) { model in
                            localRow(model)
                        }
                    }
                }

                ForEach(cloudSections, id: \.connection.id) { section in
                    Section {
                        ForEach(section.models, id: \.self) { model in
                            cloudRow(model, in: section.connection)
                        }
                    } header: {
                        Text(section.connection.name)
                    } footer: {
                        if let problem = section.connection.problem {
                            Text("\(problem). Chats through this connection may fail until that is fixed in Full Studio.")
                        }
                    }
                }

                if chat.connections.isEmpty, !isRefreshing {
                    Section {
                        Text("Connections added in Full Studio (Settings › Connections) appear here, so you can chat with cloud models.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.mutedForeground)
                    } header: {
                        Text("Cloud models")
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search models")
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: failure) { _, failure in
                // The message sits above the list, which may be scrolled away from it.
                guard failure != nil else { return }
                withAnimation { proxy.scrollTo(Self.failureID, anchor: .top) }
            }
            .onChange(of: variantChoice?.id) { _, id in
                // The chooser opens from the model's row, which may have been scrolled away.
                if let id { proxy.scrollTo(id) }
            }
            }
            .refreshable { await refresh() }
            .task { await refresh() }
            .modelSwapConfirmation(onLoaded: { dismiss() }) { failure = $0 }
            .sheet(item: $optionsModel) { model in
                LoadOptionsSheet(model: model) { variant, options in
                    start(model, variant: variant, options: options)
                }
            }
            .sheet(item: $infoModel) { choice in
                CloudModelInfoSheet(modelID: choice.model, connection: choice.connection)
            }
            .sheet(isPresented: $showsContextDetails) { ContextDetailsSheet() }
            .environment(\.showContextDetails) { showsContextDetails = true }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// What is answering now, and what is in memory on the server.
    @ViewBuilder
    private var currentSection: some View {
        if let cloud = chat.cloudModel {
            Section("In use") {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.primary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cloud.title)
                            .font(.body.weight(.medium))
                        Text(cloud.providerName)
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                        if let usage = chat.openChatContextUsage {
                            ContextUsageLabel(used: usage.used, window: usage.window)
                        }
                    }
                }
                settingsRow
            }
            .task(id: cloud.id) { await chat.loadCloudContextWindow() }
        }
        if chat.choosesAmongLoadedModels {
            loadedModelsSection
        } else if let status = chat.status, status.hasModel {
            // The buttons go under the name at the largest text sizes.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 12))
            Section(chat.cloudModel == nil ? "Loaded" : "Loaded on the server") {
                layout {
                    if chat.cloudModel == nil {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Theme.primary)
                            .accessibilityLabel("In use")
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(serverModelTitle(status))
                            .font(.body.weight(.medium))
                        Text(loadedSubtitle(status))
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                        if chat.cloudModel == nil, let usage = chat.openChatContextUsage {
                            ContextUsageLabel(used: usage.used, window: usage.window)
                        }
                    }
                    if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                    if chat.cloudModel != nil {
                        Button("Use") {
                            chat.useServerModel()
                            Haptics.tap()
                            dismiss()
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.bordered)
                        .tint(Theme.primary)
                    }
                    Button("Unload") {
                        failure = nil
                        Task { failure = await chat.unloadActiveModel() }
                    }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.bordered)
                    .tint(Theme.mutedForeground)
                    .accessibilityLabel("Unload \(serverModelTitle(status))")
                }
                if chat.cloudModel == nil { settingsRow }
            }
        }
    }

    /// Under the model in use: Settings, where its sampling and the chat's are.
    @ViewBuilder
    private var settingsRow: some View {
        if let openChatSettings {
            Button {
                openChatSettings()
            } label: {
                Label("Chat settings", systemImage: "gearshape")
            }
        }
    }

    /// Full Studio's "Keep multiple models loaded", saved on the server for
    /// every device.
    private func keepsLoadedToggle(_ keeps: Bool) -> some View {
        Toggle("Keep multiple models loaded", isOn: Binding(
            get: { savingKeepsLoaded ?? keeps },
            set: { keep in
                failure = nil
                savingKeepsLoaded = keep
                Task {
                    failure = await chat.setKeepsModelsLoaded(keep)
                    savingKeepsLoaded = nil
                }
            }
        ))
        .disabled(savingKeepsLoaded != nil)
    }

    /// What loading a model does while models are kept loaded, in Full
    /// Studio's words for "When they fit" and "Always".
    private var keepsLoadedDescription: String? {
        guard chat.keepsModelsLoaded == true else { return nil }
        if chat.status?.multiModelMode == "always" {
            return "Loading a model never unloads another. A model that does not fit is not loaded."
        }
        return "Loading a model keeps the others when they fit. When they don't, it unloads the ones not in use first, then the active one."
    }

    /// Every model the server keeps loaded, each one selectable, when there
    /// is more than one.
    private var loadedModelsSection: some View {
        Section {
            ForEach(chat.loadedModels) { loaded in
                LoadedModelRow(
                    loaded: loaded,
                    subtitle: loadedModelSubtitle(loaded),
                    onChoose: {
                        failure = nil
                        Haptics.tap()
                        Task { await chat.useLoadedModel(loaded) }
                        dismiss()
                    },
                    onUnload: {
                        failure = nil
                        Task { failure = await chat.unloadActiveModel(loaded) }
                    }
                )
            }
            if chat.cloudModel == nil { settingsRow }
        } header: {
            Text(chat.cloudModel == nil ? "Loaded" : "Loaded on the server")
        } footer: {
            Text("The server keeps these models loaded. Choose the one that answers.")
        }
    }

    /// What else the server holds in memory, each with its own Unload, as
    /// in the web app's loaded-models panel.
    private var otherModelsSection: some View {
        Section("Also in memory") {
            ForEach(otherModels) { other in
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(other.title)
                            .font(.body)
                            .lineLimit(2)
                        Text([other.kindLabel, other.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    if unloadingOther == other.id {
                        ProgressView()
                    } else {
                        Button("Unload") { unload(other) }
                            .font(.subheadline.weight(.medium))
                            .buttonStyle(.bordered)
                            .tint(Theme.mutedForeground)
                            .disabled(unloadingOther != nil)
                            .accessibilityLabel("Unload \(other.title)")
                    }
                }
            }
        }
    }

    private func unload(_ other: OtherLoadedModel) {
        failure = nil
        unloadingOther = other.id
        Task {
            failure = await chat.unloadOtherModel(other)
            otherModels = await chat.otherLoadedModels()
            unloadingOther = nil
        }
    }

    /// The quantization, and for the model that answers, what its status reports.
    private func loadedModelSubtitle(_ loaded: LoadedModel) -> String {
        var pieces = [loaded.quant].compactMap { $0 }
        if let status = chat.status, chat.answeringLoadedModel?.isSame(as: loaded) == true,
           chat.statusDescribesAnsweringModel {
            pieces += loadedDetails(status)
        }
        return pieces.isEmpty ? "Ready" : pieces.joined(separator: " · ")
    }

    private func serverModelTitle(_ status: InferenceStatus) -> String {
        chat.models.first(where: { status.isServing($0) })?.displayName ?? status.title
    }

    private func localRow(_ model: LocalModel) -> some View {
        HStack(spacing: 8) {
            modelRow(model)
            if model.format == "gguf" { loadOptionsButton(model) }
        }
        .modifier(FavoriteActions(isFavorite: chat.modelFavorites.map { _ in chat.isFavorite(model) }) {
            await chat.toggleFavorite(model)
        } onFailure: { failure = $0 })
        // On the row, so iPad's popover points at the model that was tapped.
        .confirmationDialog(
            "Choose a quantization",
            isPresented: variantPresented(for: model),
            titleVisibility: .visible,
            presenting: variantChoice
        ) { choice in
            ForEach(choice.variants) { variant in
                Button("\(variant.quant) · \(ByteCountFormatter.string(fromByteCount: variant.sizeBytes, countStyle: .file))") {
                    start(choice.model, variant: variant.quant)
                }
            }
        } message: { choice in
            Text(choice.model.displayName)
        }
    }

    private func modelRow(_ model: LocalModel) -> some View {
        let isServing = chat.status?.isServing(model) ?? false
        // With several models loaded, only the one that answers is checked.
        let loaded = chat.loadedModel(for: model)
        let isAnswering = loaded.map { $0.isSame(as: chat.answeringLoadedModel ?? $0) } ?? isServing
        let isActive = isAnswering && chat.cloudModel == nil
        let isLoading = chat.loadProgress?.loadID == model.loadID || resolvingVariants == model.loadID
        return Button {
            if let loaded {
                // Already in memory beside others: answers with no reload.
                Haptics.tap()
                Task { await chat.useLoadedModel(loaded) }
                dismiss()
            } else if isServing {
                // Already in memory: just switch back to it.
                chat.useServerModel()
                Haptics.tap()
                dismiss()
            } else {
                choose(model)
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    FavoriteActions.title(model.displayName, isFavorite: chat.isFavorite(model))
                        .font(.body)
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(2)
                    if !model.subtitle.isEmpty {
                        Text(model.subtitle)
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
                Spacer(minLength: 8)
                if isLoading {
                    ProgressView()
                } else if isActive {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chat.loadProgress != nil || resolvingVariants != nil || isActive)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    /// Opens the context length and KV cache choice for one load of a GGUF
    /// model, the loaded one included.
    private func loadOptionsButton(_ model: LocalModel) -> some View {
        Button {
            failure = nil
            optionsModel = model
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.body)
                .foregroundStyle(Theme.iconForeground)
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(chat.loadProgress != nil || resolvingVariants != nil)
        .accessibilityLabel("Load with options")
        .accessibilityHint(model.displayName)
    }

    /// `showsConnection` names the connection under the model, for the
    /// Favorites section.
    private func cloudRow(_ model: String, in connection: ProviderConnection, showsConnection: Bool = false) -> some View {
        let isActive = chat.isSelected(model, in: connection)
        return Button {
            failure = nil
            chat.select(model, in: connection)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    FavoriteActions.title(model, isFavorite: chat.isFavorite(model, in: connection))
                        .font(.body)
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(2)
                    if showsConnection {
                        Text(connection.name)
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
                Spacer(minLength: 8)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chat.loadProgress != nil || isActive)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .modifier(FavoriteActions(isFavorite: chat.modelFavorites.map { _ in chat.isFavorite(model, in: connection) }) {
            await chat.toggleFavorite(model, in: connection)
        } onFailure: { failure = $0 } onInfo: {
            infoModel = CloudModelChoice(model: model, connection: connection)
        })
    }

    private func loadedSubtitle(_ status: InferenceStatus) -> String {
        let pieces = loadedDetails(status)
        return pieces.isEmpty ? "Ready" : pieces.joined(separator: " · ")
    }

    private func loadedDetails(_ status: InferenceStatus) -> [String] {
        var pieces: [String] = []
        if let context = status.contextLength, context > 0 {
            pieces.append("\(context.formatted(.number.notation(.compactName))) context")
        }
        if status.isVision { pieces.append("Vision") }
        if status.supportsReasoning { pieces.append("Reasoning") }
        return pieces
    }

    private func refresh() async {
        isRefreshing = true
        async let status: Void = chat.refreshStatus()
        async let models = chat.refreshModels()
        async let connections: Void = chat.refreshConnections()
        async let favorites: Void = chat.refreshFavorites()
        async let others = chat.otherLoadedModels()
        let (_, listError, _, _) = await (status, models, connections, favorites)
        if let listError, chat.loadProgress == nil { failure = listError }
        isRefreshing = false
        // Not waited for above: a slow runtime's status must not hold up the model list.
        otherModels = await others
    }

    private func choose(_ model: LocalModel) {
        guard model.requiresVariant else {
            start(model, variant: nil)
            return
        }
        resolvingVariants = model.loadID
        Task {
            let variants = await chat.downloadedVariants(of: model)
            resolvingVariants = nil
            switch variants.count {
            case 0: start(model, variant: nil)
            case 1: start(model, variant: variants[0].quant)
            default:
                // The choice opens on the model's row: show it again if a search hid it meanwhile.
                if !filtered.contains(where: { $0.id == model.id }) { query = "" }
                variantChoice = VariantChoice(model: model, variants: variants)
            }
        }
    }

    private func start(_ model: LocalModel, variant: String?, options: LoadOptions? = nil) {
        Haptics.tap()
        failure = nil
        Task {
            failure = await chat.load(model, variant: variant, options: options)
            if failure == nil, chat.status?.isServing(model) == true { dismiss() }
        }
    }

    private func variantPresented(for model: LocalModel) -> Binding<Bool> {
        Binding(get: { variantChoice?.model.id == model.id }, set: { if !$0 { variantChoice = nil } })
    }
}

/// Star and unstar by swipe or long press, when the server keeps favorites
/// (`isFavorite` is nil when it does not), and Info in the long-press menu
/// when the row has one.
private struct FavoriteActions: ViewModifier {
    let isFavorite: Bool?
    let toggle: () async -> String?
    let onFailure: (String) -> Void
    var onInfo: (() -> Void)?

    /// The model's name, with a filled star after it when it is a favorite.
    static func title(_ name: String, isFavorite: Bool) -> Text {
        guard isFavorite else { return Text(name) }
        let star = Text(Image(systemName: "star.fill")).accessibilityLabel("Favorite")
        return Text(name) + Text(" ") + star.font(.footnote).foregroundStyle(Theme.primary)
    }

    func body(content: Content) -> some View {
        if let isFavorite {
            content
                .swipeActions(edge: .leading) {
                    button(isFavorite).tint(Theme.primary)
                }
                .contextMenu {
                    button(isFavorite)
                    infoButton
                }
        } else if onInfo != nil {
            content.contextMenu { infoButton }
        } else {
            content
        }
    }

    @ViewBuilder
    private var infoButton: some View {
        if let onInfo {
            Button(action: onInfo) {
                Label("Info", systemImage: "info.circle")
            }
        }
    }

    private func button(_ isFavorite: Bool) -> some View {
        Button {
            Haptics.tap()
            Task { if let message = await toggle() { onFailure(message) } }
        } label: {
            Label(isFavorite ? "Remove favorite" : "Favorite", systemImage: isFavorite ? "star.slash" : "star")
        }
    }
}

private struct LoadProgressRow: View {
    let progress: ModelLoadProgress

    private var caption: String {
        switch progress.phase {
        case "downloading": return "Downloading"
        case "fit": return "Fitting to memory"
        case "mmap": return "Loading into memory"
        case "ready": return "Finishing up"
        case "starting": return "Starting the engine"
        case "loading_weights": return "Loading weights"
        case "warming_up": return "Warming up"
        default: return "Loading"
        }
    }

    /// The phase, then bytes, rate and time left when the server reports them.
    private var detail: String {
        [caption, progress.transferDetail].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(progress.displayName)
                    .font(.body.weight(.medium))
                Spacer()
                if let fraction = progress.fraction {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            Text(detail)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.mutedForeground)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Settings

/// Opens Settings over the chat, closing the model list first when it is
/// open; set by the chat screen. Always equal, like `OpenChatInStudioAction`.
struct OpenChatSettingsAction: Equatable {
    let handler: () -> Void

    func callAsFunction() { handler() }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct OpenChatSettingsKey: EnvironmentKey {
    static let defaultValue: OpenChatSettingsAction? = nil
}

extension EnvironmentValues {
    var openChatSettings: OpenChatSettingsAction? {
        get { self[OpenChatSettingsKey.self] }
        set { self[OpenChatSettingsKey.self] = newValue }
    }
}

struct SettingsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var confirmSignOut = false
    @State private var hasMemory = false

    var body: some View {
        @Bindable var settings = app.chat.settings

        NavigationStack {
            Form {
                // What belongs to the chat and model on screen comes first. A
                // new chat has no settings of its own yet, and an archived
                // one keeps its own until restored: first come those a new
                // chat starts with.
                if hasChatSettings {
                    ThisChatSettingsSection()
                } else {
                    newChatSections
                }

                ModelSamplingSection()

                PresetSection()

                FastModeSection()

                responseLengthSection

                ToolLoopSettingsSection()

                Section("Appearance") {
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(Appearance.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                GlobalSystemPromptSection()

                CustomInstructionsSection()

                if hasChatSettings {
                    newChatSections
                }

                DefaultPermissionSection()

                Section {
                    Toggle("Notify when a reply finishes", isOn: notifyBinding)
                    if notifications.isBlocked {
                        Button("Allow notifications in Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Also when a tool call is waiting for your approval. Works for about half a minute after you leave the app. "
                        + onDeviceReplyNote)
                }
                .task { await notifications.refreshPermission() }

                Section {
                    NavigationLink("Archived chats") {
                        ArchivedChatsView { dismiss() }
                    }
                    NavigationLink("Read aloud") {
                        ReadAloudSettingsView()
                    }
                    if hasMemory {
                        NavigationLink("Memory") {
                            MemorySettingsView()
                        }
                    }
                    if app.chat.research.supported, app.chat.accountSettings.research != nil {
                        NavigationLink("Deep research") {
                            DeepResearchSettingsView()
                        }
                    }
                }

                Section("Server") {
                    LabeledContent("Address", value: app.serverURL?.absoluteString ?? "—")
                    if let version = app.serverVersion {
                        LabeledContent("Studio version", value: version)
                    }
                    NavigationLink("Change password") {
                        ChangePasswordForm()
                    }
                    Button("Change server") {
                        dismiss()
                        Task { await app.changeServer() }
                    }
                    Button("Sign out", role: .destructive) {
                        confirmSignOut = true
                    }
                    // On the button, so iPad's popover points at it.
                    .confirmationDialog("Sign out of \(app.serverHost)?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                        Button("Sign out", role: .destructive) {
                            dismiss()
                            Task { await app.signOut() }
                        }
                    }
                }

                Section {
                    LabeledContent("App version", value: Self.appVersion)
                } footer: {
                    Text("Chats are stored on your Studio server, so they stay in sync with the web app.")
                }
            }
            // The seed fields' number pad has no return key.
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .task { hasMemory = await app.chat.hasLearnedMemory() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        // On the stack, not the form, so coming back from a page here does
        // not read again and drop what is being typed.
        .task { await app.chat.refreshChatMemory() }
    }

    /// What happens to a reply on this device when the app is left.
    private var onDeviceReplyNote: String {
        guard let model = app.chat.cloudModel, model.isOnDevice else {
            return "A longer reply keeps going on your server but can't notify you."
        }
        return model.runsLlama
            ? "A \(model.title) reply stops when you leave the app."
            : "An Apple Intelligence reply stops when iOS suspends the app."
    }

    /// Whether "This chat" shows, for a saved chat that is not archived.
    private var hasChatSettings: Bool {
        app.chat.currentThread != nil && !app.chat.openChatIsArchived
    }

    /// This device's system prompt, temperature and sampling: what a new
    /// chat starts with, and what chats without their own use.
    @ViewBuilder
    private var newChatSections: some View {
        @Bindable var settings = app.chat.settings

        Section {
            TextField(
                "You are a helpful assistant.",
                text: $settings.systemPrompt,
                axis: .vertical
            )
            .lineLimit(3...8)
        } header: {
            Text("System prompt")
        } footer: {
            Text("For new chats from this device, and chats that don't have their own.")
        }

        Section {
            Toggle("Use the model's default", isOn: temperatureIsDefault)
            if let temperature = settings.temperature {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Temperature")
                        Spacer()
                        Text(temperature.formatted(.number.precision(.fractionLength(2))))
                            .monospacedDigit()
                            .foregroundStyle(Theme.mutedForeground)
                    }
                    Slider(value: temperatureValue, in: 0...(app.chat.cloudModel?.maxTemperature ?? 2), step: 0.05)
                }
            }
        } header: {
            Text("Temperature")
        } footer: {
            Text("For new chats from this device, and chats that don't set their own.")
        }

        // The same choice as the composer's chip. An archived chat shows these
        // sections too, but thinking there is its own, so only a new chat.
        if app.chat.currentThread == nil, let controls = app.chat.reasoningControls {
            Section {
                if !controls.levels.isEmpty {
                    ThinkingPicker(chat: app.chat)
                } else if controls.showsToggle {
                    Toggle("Think before answering", isOn: Binding(
                        get: { app.chat.thinkingEnabled },
                        set: { app.chat.setThinking($0) }
                    ))
                } else {
                    LabeledContent("Thinking", value: "Always on")
                }
                if app.chat.preservesThinking != nil {
                    Toggle(isOn: Binding(
                        get: { app.chat.preservesThinking ?? false },
                        set: { on in Task { await app.chat.setPreserveThinking(on) } }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Preserve thinking")
                            Text("Keeps earlier replies' thinking in the prompt. Applies to every chat.")
                                .font(.caption)
                                .foregroundStyle(Theme.mutedForeground)
                        }
                    }
                }
            } header: {
                Text("Thinking")
            } footer: {
                Text("For new chats from this device.")
            }
        }

        AdvancedSamplingSection()
    }

    private var responseLengthSection: some View {
        Section {
            Toggle("No limit", isOn: maxTokensIsDefault)
            if let maxTokens = app.chat.settings.maxTokens {
                Stepper(value: maxTokensValue, in: 256...32768, step: 256) {
                    HStack {
                        Text("Max tokens")
                        Spacer()
                        Text("\(maxTokens)")
                            .monospacedDigit()
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
            }
        } header: {
            Text("Response length")
        } footer: {
            Text("For every chat on this device.")
        }
    }

    private var notifications: ReplyNotifications { app.chat.notifications }

    private var notifyBinding: Binding<Bool> {
        Binding(
            get: { notifications.isEnabled },
            set: { enabled in Task { await notifications.setEnabled(enabled) } }
        )
    }

    private var temperatureIsDefault: Binding<Bool> {
        Binding(
            get: { app.chat.settings.temperature == nil },
            set: { app.chat.settings.temperature = $0 ? nil : 0.7 }
        )
    }

    private var temperatureValue: Binding<Double> {
        Binding(
            get: { app.chat.settings.temperature ?? 0.7 },
            set: { app.chat.settings.temperature = $0 }
        )
    }

    private var maxTokensIsDefault: Binding<Bool> {
        Binding(
            get: { app.chat.settings.maxTokens == nil },
            set: { app.chat.settings.maxTokens = $0 ? nil : 4096 }
        )
    }

    private var maxTokensValue: Binding<Int> {
        Binding(
            get: { app.chat.settings.maxTokens ?? 4096 },
            set: { app.chat.settings.maxTokens = $0 }
        )
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

/// Chats hidden with Archive: tap one to read it without restoring it, as
/// in the web app, or restore them to the list or delete them, one at a
/// time, several picked after Select, as in the drawer, or every one the
/// search shows.
struct ArchivedChatsView: View {
    @Environment(AppModel.self) private var app
    /// Closes Settings, so the chat opened here shows.
    let onOpen: () -> Void

    @State private var threads: [ChatThread] = []
    @State private var isLoading = true
    @State private var deleting: ChatDeletion?
    /// The chats picked after Select, by id; nil while not selecting.
    @State private var selection: Set<String>?
    /// Shown here: the chat screen's banner is hidden behind this sheet.
    @State private var failure: String?
    @State private var query = ""
    /// The chats Restore all is asking about.
    @State private var restoringAll: [ChatThread]?
    /// Restores still being written: the chats stay listed until they end,
    /// so Restore all waits rather than send them again.
    @State private var restoring = 0

    /// Matches every word of the search in the title or the project's name,
    /// as the web app's archived chats do.
    private var shown: [ChatThread] {
        let terms = ChatSearch.terms(query)
        guard !terms.isEmpty else { return threads }
        return threads.filter { thread in
            let project = app.chat.project(id: thread.projectID)?.name ?? ""
            let haystack = ChatSearch.fold(thread.title + " " + project)
            return terms.allSatisfy(haystack.contains)
        }
    }

    private var isSearching: Bool { !ChatSearch.terms(query).isEmpty }

    var body: some View {
        List {
            if let failure {
                Section {
                    Label {
                        Text(failure)
                            .font(.subheadline)
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(Theme.destructive)
                    }
                }
            }
            ForEach(shown) { thread in
                if let selection {
                    let checked = selection.contains(thread.id)
                    Button {
                        toggleSelected(thread)
                    } label: {
                        HStack(spacing: 12) {
                            SelectionMark(checked: checked)
                            label(for: thread)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(checked ? .isSelected : [])
                } else {
                    openButton(for: thread)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                deleting = Self.deletion(of: [thread])
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(Theme.destructive)
                            Button {
                                restore([thread])
                            } label: {
                                Label("Restore", systemImage: "tray.and.arrow.up")
                            }
                            .tint(Theme.primary)
                        }
                        .contextMenu {
                            Button {
                                restore([thread])
                            } label: {
                                Label("Restore", systemImage: "tray.and.arrow.up")
                            }
                            Button(role: .destructive) {
                                deleting = Self.deletion(of: [thread])
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
        }
        .overlay {
            if isLoading {
                ProgressView()
            } else if threads.isEmpty {
                ContentUnavailableView(
                    "No archived chats",
                    systemImage: "archivebox",
                    description: Text("Chats you archive are kept here.")
                )
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(
            text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search archived chats"
        )
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selection {
                selectionBar(selection)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if selection != nil || !threads.isEmpty {
                    Button(selection == nil ? "Select" : "Cancel") {
                        withAnimation(.snappy(duration: 0.2)) { selection = selection == nil ? [] : nil }
                    }
                    .accessibilityLabel(selection == nil ? "Select chats" : "Cancel selection")
                }
            }
            if selection == nil, !shown.isEmpty {
                ToolbarItem(placement: .bottomBar) {
                    Button(isSearching ? "Restore results" : "Restore all") { restoringAll = shown }
                        .disabled(restoring > 0)
                }
            }
        }
        .confirmationDialog(
            restoringAll.map { $0.count == 1 ? "Restore 1 chat?" : "Restore \($0.count) chats?" } ?? "",
            isPresented: Binding(get: { restoringAll != nil }, set: { if !$0 { restoringAll = nil } }),
            titleVisibility: .visible,
            presenting: restoringAll
        ) { chosen in
            Button(chosen.count == 1 ? "Restore 1 chat" : "Restore \(chosen.count) chats") { restore(chosen) }
        } message: { chosen in
            Text(chosen.count == 1 ? "It goes back to the chat list." : "They go back to the chat list.")
        }
        .navigationTitle("Archived chats")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            threads = await app.chat.archivedThreads()
            isLoading = false
        }
        .sheet(item: $deleting) { deletion in
            DeleteChatSheet(
                title: deletion.rows.first?.thread.title ?? "",
                count: deletion.rows.count,
                deletesFiles: app.chat.deletesChatFilesByDefault
            ) { deleteFiles in
                selection = nil
                delete(deletion.rows.map(\.thread), deletingFiles: deleteFiles)
            }
        }
    }

    /// Opens the chat to read without restoring it.
    private func openButton(for thread: ChatThread) -> some View {
        Button {
            app.chat.openArchived(thread)
            onOpen()
        } label: {
            label(for: thread)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the chat to read")
    }

    private func label(for thread: ChatThread) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(thread.title.isEmpty ? "New chat" : thread.title)
                .lineLimit(1)
            Text(thread.updatedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selectionBar(_ selection: Set<String>) -> some View {
        let chosen = threads.filter { selection.contains($0.id) }
        // Select all takes the chats the search shows, as in the drawer.
        let shownIDs = shown.map(\.id)
        let allSelected = !shownIDs.isEmpty && shownIDs.allSatisfy(selection.contains)
        return SidebarSelectionBar(
            count: chosen.count,
            allSelected: allSelected,
            onSelectAll: {
                self.selection = allSelected ? selection.subtracting(shownIDs) : selection.union(shownIDs)
            },
            onArchive: {
                self.selection = nil
                restore(chosen)
            },
            onDelete: { deleting = Self.deletion(of: chosen) },
            archiveTitle: "Restore",
            archiveIcon: "tray.and.arrow.up"
        )
        .background(.bar)
    }

    private func toggleSelected(_ thread: ChatThread) {
        guard var picked = selection else { return }
        if picked.contains(thread.id) { picked.remove(thread.id) } else { picked.insert(thread.id) }
        selection = picked
    }

    /// Archived chats are listed one per pane, so each is a row of its own.
    private static func deletion(of threads: [ChatThread]) -> ChatDeletion {
        ChatDeletion(rows: threads.map { SidebarRow(panes: [$0]) })
    }

    private func remove(_ ids: Set<String>) {
        threads.removeAll { ids.contains($0.id) }
    }

    private func delete(_ chosen: [ChatThread], deletingFiles: Bool) {
        failure = nil
        Task {
            if await app.chat.delete(chosen, deletingFiles: deletingFiles) {
                remove(Set(chosen.map(\.id)))
            } else {
                failure = chosen.count == 1
                    ? "Couldn't delete “\(chosen[0].title)”. Check the connection and try again."
                    : "Couldn't delete the chats. Check the connection and try again."
            }
        }
    }

    private func restore(_ chosen: [ChatThread]) {
        failure = nil
        restoring += 1
        Task {
            let restored = await app.chat.unarchive(chosen)
            restoring -= 1
            remove(restored)
            guard restored.count < chosen.count else { return }
            failure = chosen.count == 1
                ? "Couldn't restore “\(chosen[0].title)”. Check the connection and try again."
                : "Couldn't restore \(chosen.count - restored.count) of the chats. Check the connection and try again."
        }
    }
}
