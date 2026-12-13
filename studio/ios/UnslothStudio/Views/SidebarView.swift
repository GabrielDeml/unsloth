// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The chat list drawer: brand lockup, new chat, search, threads by recency.
struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Whether the drawer is on screen.
    var isOpen: Bool
    /// Bumped to put the cursor in the search field.
    var focusSearch = 0
    var onSelect: () -> Void
    var onSettings: () -> Void
    var onOpenStudio: () -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var renaming: SidebarRow?
    @State private var renameText = ""
    @State private var deleting: SidebarRow?
    /// Custom sections folded away on this device.
    @State private var collapsedSections = Set<String>()

    private var chat: ChatStore { app.chat }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Pinned chats first, in the server's order, then the web app's custom
    /// sections, then the rest by recency. Chats snoozed in the web app stay
    /// hidden until they wake; a pinned chat stays in Pinned, as in the web app.
    private var groups: [ChatGroup] {
        let now = Date()
        let visible = SidebarRow.rows(from: chat.threads).filter { !$0.isAsleep(at: now) }
        let byID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pinned = chat.pinnedIDs.compactMap { byID[$0] }
        let pinnedIDs = Set(pinned.map(\.id))
        let layout = chat.sidebarSections
        let custom = layout.sections
        let customIDs = Set(custom.map(\.id))

        let calendar = Calendar.current
        var filed: [String: [SidebarRow]] = [:]
        var buckets: [String: [SidebarRow]] = [:]
        let order = ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"]
        for row in visible where !pinnedIDs.contains(row.id) {
            if let sectionID = layout.sectionID(forRow: row.id), customIDs.contains(sectionID) {
                filed[sectionID, default: []].append(row)
                continue
            }
            let updatedAt = row.thread.updatedAt
            let key: String
            if calendar.isDateInToday(updatedAt) {
                key = order[0]
            } else if calendar.isDateInYesterday(updatedAt) {
                key = order[1]
            } else {
                let days = calendar.dateComponents([.day], from: updatedAt, to: now).day ?? 99
                key = days < 7 ? order[2] : (days < 30 ? order[3] : order[4])
            }
            buckets[key, default: []].append(row)
        }
        let sectioned = custom.compactMap { section in
            filed[section.id].map {
                ChatGroup(
                    id: "section:" + section.id, title: section.name,
                    rows: layout.ordered($0, in: section, id: \.id), sectionID: section.id
                )
            }
        }
        let dated = order.compactMap { key in buckets[key].map { ChatGroup(id: "date:" + key, title: key, rows: $0) } }
        return (pinned.isEmpty ? [] : [ChatGroup(id: "pinned", title: "Pinned", rows: pinned)]) + sectioned + dated
    }

    /// Search results: matches in titles and questions, then in replies.
    private var searchRows: [(row: SidebarRow, snippet: String?)] {
        let byID = Dictionary(
            SidebarRow.rows(from: chat.threads).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        return chat.search.hits.compactMap { hit in byID[hit.rowID].map { ($0, hit.snippet) } }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isShort { header }
            newChatButton
            searchField
            threadList
            footer
        }
        .background(Theme.sidebar.ignoresSafeArea())
        .onChange(of: isOpen) { _, open in
            // However the drawer closes, the keyboard goes with it.
            if !open { searchFocused = false }
            if open { Task { await chat.refreshReplyingThreads() } }
        }
        .onChange(of: searchFocused) { _, focused in
            if focused { chat.search.prepare(threads: chat.threads) }
        }
        .onChange(of: query) { _, text in
            chat.search.update(query: text, threads: chat.threads)
            // Chats that changed since the field was focused are read again.
            if isSearching { chat.search.prepare(threads: chat.threads) }
        }
        .onChange(of: chat.threads) { _, threads in
            // New and changed chats are read while search is in use, not only
            // when the field is focused.
            if searchFocused || isSearching { chat.search.prepare(threads: threads) }
            if isSearching { chat.search.update(query: query, threads: threads) }
        }
        .onChange(of: focusSearch) { _, _ in
            searchFocused = true
        }
        .alert("Rename chat", isPresented: renamePresented) {
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let row = renaming {
                    let title = renameText
                    // Both panes of a compare chat carry its name.
                    Task {
                        for pane in row.panes { await chat.rename(pane, to: title) }
                    }
                }
                renaming = nil
            }
        }
        .confirmationDialog(
            "Delete this chat?",
            isPresented: deletePresented,
            titleVisibility: .visible,
            presenting: deleting
        ) { row in
            Button("Delete", role: .destructive) {
                Task {
                    for pane in row.panes { await chat.delete(pane) }
                }
            }
        } message: { row in
            Text("“\(row.thread.title)” will be removed from the server for every device.")
        }
        .presentsOverChat(renaming != nil || deleting != nil)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image("Logo")
                .resizable()
                .frame(width: 30, height: 30)
                .clipShape(Circle())
                .accessibilityHidden(true)
            Text("unsloth")
                .font(.title2.weight(.semibold))
                .fontDesign(.rounded)
                .foregroundStyle(Theme.foreground)
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private var newChatButton: some View {
        Button {
            chat.newChat()
            onSelect()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.and.pencil")
                    .font(.body.weight(.medium))
                    .accessibilityHidden(true)
                Text("New chat")
                    .font(.body.weight(.medium))
                Spacer()
            }
            .foregroundStyle(Theme.foreground)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.mutedForeground)
                .accessibilityHidden(true)
            TextField("Search chats", text: $query)
                .focused($searchFocused)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.mutedForeground)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: 38)
        .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var threadList: some View {
        List {
            if isSearching {
                searchResults
            } else {
                chatSections
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 40)
        .refreshable { await chat.refreshThreads() }
    }

    @ViewBuilder
    private var searchResults: some View {
        let results = searchRows
        ForEach(results, id: \.row.id) { result in
            row(for: result.row, snippet: result.snippet)
        }
        if chat.search.isIndexing {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Searching messages…")
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if results.isEmpty, chat.search.answeredQuery == query {
            Text("No chats found")
                .font(.subheadline)
                .foregroundStyle(Theme.mutedForeground)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var chatSections: some View {
        if chat.threads.isEmpty {
            Group {
                if chat.isLoadingThreads {
                    ProgressView()
                } else {
                    Text("No chats yet")
                        .font(.subheadline)
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        ForEach(groups) { group in
            let collapsed = group.sectionID.map(collapsedSections.contains) ?? false
            Section {
                if !collapsed {
                    ForEach(group.rows) { row in
                        self.row(for: row)
                    }
                }
            } header: {
                if let sectionID = group.sectionID {
                    sectionHeader(group.title, id: sectionID, collapsed: collapsed)
                } else {
                    groupTitle(group.title)
                }
            }
            .listSectionSeparator(.hidden)
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(Theme.mutedForeground)
            .textCase(nil)
            .padding(.leading, 4)
    }

    /// A custom section's title folds its chats away and back.
    private func sectionHeader(_ title: String, id: String, collapsed: Bool) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                if collapsed { collapsedSections.remove(id) } else { collapsedSections.insert(id) }
            }
        } label: {
            HStack(spacing: 4) {
                groupTitle(title)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.mutedForeground)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .accessibilityHidden(true)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        .accessibilityAddTraits(.isHeader)
    }

    private func row(for row: SidebarRow, snippet: String? = nil) -> some View {
        let thread = row.thread
        let selected = row.panes.contains { $0.id == chat.currentThreadID }
        let pinned = chat.isPinned(thread)
        let replying = chat.replyingThreadIDs
        let isReplying = row.panes.contains { replying.contains($0.id) }
        let waiting = chat.approvalWaitingThreadIDs
        let isWaiting = row.panes.contains { waiting.contains($0.id) }
        return Button {
            chat.open(thread)
            onSelect()
        } label: {
            HStack(spacing: 8) {
                if row.panes.contains(where: { chat.isCharacterChat($0) }) {
                    Image(systemName: "theatermasks")
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                        .accessibilityLabel("Character chat")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(thread.title)
                        .font(.subheadline)
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1)
                    if let snippet {
                        Text(snippet)
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isWaiting {
                    Image(systemName: "hand.raised.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.primary)
                        .accessibilityLabel("Waiting for approval")
                } else if isReplying {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Replying")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, snippet == nil ? 8 : 7)
            .frame(minHeight: 40)
            .background(
                selected ? Theme.accent : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 10, style: .continuous))
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .leading) {
            Button {
                chat.setPinned(thread, !pinned)
            } label: {
                Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
            }
            .tint(Theme.primary)
            .disabled(!chat.canPin(thread))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleting = row
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                archive(row)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(Theme.mutedForeground)
        }
        .contextMenu {
            Button {
                chat.setPinned(thread, !pinned)
            } label: {
                Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
            }
            .disabled(!chat.canPin(thread))
            sectionMenu(for: thread)
            Button {
                beginRename(row)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            if !row.isCompare {
                Button {
                    Task { await chat.regenerateTitle(thread) }
                } label: {
                    Label("Regenerate title", systemImage: "sparkles")
                }
            }
            ShareLink(
                item: ChatShareItem { [chat] in try await chat.markdown(for: thread) },
                preview: SharePreview(thread.title)
            ) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            if !row.isCompare {
                Button {
                    Task { await chat.fork(thread) }
                    onSelect()
                } label: {
                    Label("Fork", systemImage: "arrow.triangle.branch")
                }
                .disabled(!chat.canFork(thread))
            }
            Divider()
            Button {
                archive(row)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            Button(role: .destructive) {
                deleting = row
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    /// Files the row in one of the web app's sections, or takes it out.
    @ViewBuilder
    private func sectionMenu(for thread: ChatThread) -> some View {
        let sections = chat.sidebarSections.sections
        if !sections.isEmpty {
            let current = chat.sidebarSections.sectionID(forRow: thread.rowID)
            Menu {
                ForEach(sections) { section in
                    Button {
                        chat.move(thread, toSection: section.id)
                    } label: {
                        if section.id == current {
                            Label(section.name, systemImage: "checkmark")
                        } else {
                            Text(section.name)
                        }
                    }
                }
                if current != nil {
                    Divider()
                    Button {
                        chat.move(thread, toSection: nil)
                    } label: {
                        Label("Remove from section", systemImage: "folder.badge.minus")
                    }
                }
            } label: {
                Label("Move to section", systemImage: "folder")
            }
        }
    }

    private func archive(_ row: SidebarRow) {
        Task {
            for pane in row.panes { await chat.archive(pane) }
        }
    }

    /// A phone on its side: the logo goes and the footer becomes one row,
    /// which leaves the height to the chats.
    private var isShort: Bool { verticalSizeClass == .compact }

    @ViewBuilder
    private var footer: some View {
        if isShort {
            HStack(spacing: 0) {
                shortFooterButton("Full Studio", icon: "macwindow", action: onOpenStudio)
                shortFooterButton("Settings", icon: "gearshape", action: onSettings)
            }
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 0.5)
            }
        } else {
            fullFooter
        }
    }

    private func shortFooterButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.foreground)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var fullFooter: some View {
        VStack(spacing: 0) {
            Button(action: onOpenStudio) {
                HStack(spacing: 10) {
                    Image(systemName: "macwindow")
                        .font(.body.weight(.medium))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Full Studio")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.foreground)
                        Text("Training, images, hub and more")
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                        .foregroundStyle(Theme.mutedForeground)
                }
                .foregroundStyle(Theme.iconForeground)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            settingsButton
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 0.5)
        }
    }

    private var settingsButton: some View {
        Button(action: onSettings) {
            HStack(spacing: 10) {
                Image(systemName: "gearshape")
                    .font(.body.weight(.medium))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Settings")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.foreground)
                    Text(app.serverHost)
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                }
                Spacer()
            }
            .foregroundStyle(Theme.iconForeground)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func beginRename(_ row: SidebarRow) {
        renameText = row.thread.title
        renaming = row
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var deletePresented: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
}

/// A titled group of the chat list: Pinned, a custom section, or a date.
private struct ChatGroup: Identifiable {
    let id: String
    let title: String
    let rows: [SidebarRow]
    /// Set for a custom section, which folds away.
    var sectionID: String?
}

/// One entry of the chat list: a chat, or both panes of a compare chat made
/// in the web app, which share one row as they do there.
struct SidebarRow: Identifiable, Equatable {
    /// The newest pane first; it is the one a tap opens.
    let panes: [ChatThread]

    var id: String { thread.rowID }
    var thread: ChatThread { panes[0] }
    var isCompare: Bool { thread.pairID != nil }

    func isAsleep(at now: Date) -> Bool {
        panes.contains { $0.isAsleep(at: now) }
    }

    /// Groups threads, in list order, into rows.
    static func rows(from threads: [ChatThread]) -> [SidebarRow] {
        var order: [String] = []
        var panes: [String: [ChatThread]] = [:]
        for thread in threads {
            if panes[thread.rowID] == nil { order.append(thread.rowID) }
            panes[thread.rowID, default: []].append(thread)
        }
        return order.compactMap { panes[$0].map(SidebarRow.init(panes:)) }
    }
}
