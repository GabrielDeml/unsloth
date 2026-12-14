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
    @State private var renaming: ChatRename?
    @State private var deleting: ChatDeletion?
    @State private var namingProject: ProjectNaming?
    @State private var deletingProject: ChatProject?
    @State private var projectDetails: ChatProject?
    @State private var namingSection: SectionNaming?
    @State private var removingSection: SidebarSections.Section?
    /// The row whose custom sleep time is being picked.
    @State private var choosingSleepTime: SidebarRow?
    /// The Sleeping group starts folded, as in the web app.
    @State private var showsSleeping = false
    /// Custom sections, the Projects group and projects folded away on this device.
    @State private var collapsedSections = Set<String>()
    @State private var collapsedProjects = Set<String>()
    /// Projects showing all their chats, not only the newest few.
    @State private var expandedProjects = Set<String>()
    @State private var showsAllProjects = false
    /// Search shows every matching project, not only the first few.
    @State private var showsAllProjectHits = false
    /// The rows picked after Select, by row id; nil while not selecting.
    @State private var selection: Set<String>?
    @ScaledMetric(relativeTo: .caption) private var unreadDotSize: CGFloat = 8

    private var chat: ChatStore { app.chat }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Pinned chats first, in the server's order, then the web app's custom
    /// sections, then the projects with their chats, then the rest by
    /// recency, as the web sidebar shows them. Sleeping chats leave these
    /// groups for the Sleeping group at the bottom until they wake; a pinned
    /// chat then returns to Pinned, and a chat filed in a section to its
    /// section, as in the web app.
    private var groups: SidebarGroups {
        // Read so the list draws again when a sleep time passes.
        _ = chat.sleepTick
        let now = Date()
        let all = SidebarRow.rows(from: chat.listedThreads)
        let visible = all.filter { !$0.isAsleep(at: now) }
        let byID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pinned = chat.pinnedIDs.compactMap { byID[$0] }
        let pinnedIDs = Set(pinned.map(\.id))
        let layout = chat.sidebarSections
        let custom = layout.sections
        let customIDs = Set(custom.map(\.id))
        let projects = ChatProject.byActivity(chat.projects, threads: chat.listedThreads)
        let projectIDs = Set(projects.map(\.id))

        let calendar = Calendar.current
        var filed: [String: [SidebarRow]] = [:]
        var inProject: [String: [SidebarRow]] = [:]
        var buckets: [String: [SidebarRow]] = [:]
        let order = ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"]
        for row in visible where !pinnedIDs.contains(row.id) {
            if let sectionID = layout.sectionID(forRow: row.id), customIDs.contains(sectionID) {
                filed[sectionID, default: []].append(row)
                continue
            }
            // A chat of a project the phone does not list stays with the dates.
            if let projectID = row.thread.projectID, projectIDs.contains(projectID) {
                inProject[projectID, default: []].append(row)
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
        // An empty section shows too, as in the web app, so it can be renamed or removed here.
        let sectioned = custom.map { section in
            ChatGroup(
                id: "section:" + section.id, title: section.name,
                rows: layout.ordered(filed[section.id] ?? [], in: section, id: \.id), sectionID: section.id
            )
        }
        let dated = order.compactMap { key in buckets[key].map { ChatGroup(id: "date:" + key, title: key, rows: $0) } }
        return SidebarGroups(
            leading: (pinned.isEmpty ? [] : [ChatGroup(id: "pinned", title: "Pinned", rows: pinned)]) + sectioned,
            projects: projects.map { ProjectFolder(project: $0, rows: inProject[$0.id] ?? []) },
            dated: dated,
            sleeping: all.filter { $0.isAsleep(at: now) }
        )
    }

    /// Search results: matches in titles and questions, then in replies.
    private var searchRows: [(row: SidebarRow, snippet: String?)] {
        let byID = Dictionary(
            SidebarRow.rows(from: chat.listedThreads).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        return chat.search.hits.compactMap { hit in byID[hit.rowID].map { ($0, hit.snippet) } }
    }

    /// Projects whose name has every word of the search, most recently used
    /// first, as the web app's search finds them.
    private var projectHits: [ChatProject] {
        let terms = ChatSearch.terms(query)
        guard !terms.isEmpty else { return [] }
        return ChatProject.byActivity(chat.projects, threads: chat.listedThreads).filter { project in
            let name = ChatSearch.fold(project.name)
            return terms.allSatisfy(name.contains)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isShort { header }
            HStack(spacing: 0) {
                newChatButton
                selectButton
            }
            searchField
            threadList
            if let selection {
                selectionBar(selection)
            } else {
                footer
            }
        }
        .background(Theme.sidebar.ignoresSafeArea())
        .onChange(of: isOpen) { _, open in
            // However the drawer closes, the keyboard goes with it.
            if !open {
                searchFocused = false
                selection = nil
            }
            if open { Task { await chat.refreshReplyingThreads() } }
        }
        .onChange(of: searchFocused) { _, focused in
            if focused { chat.search.prepare(threads: chat.listedThreads) }
        }
        .onChange(of: query) { _, text in
            chat.search.update(query: text, threads: chat.listedThreads)
            // Chats that changed since the field was focused are read again.
            if isSearching { chat.search.prepare(threads: chat.listedThreads) }
        }
        .onChange(of: chat.listedThreads) { _, threads in
            // New and changed chats are read while search is in use, not only
            // when the field is focused.
            if searchFocused || isSearching { chat.search.prepare(threads: threads) }
            if isSearching { chat.search.update(query: query, threads: threads) }
        }
        .onChange(of: focusSearch) { _, _ in
            searchFocused = true
        }
        .chatRowDialogs(
            chat: chat, renaming: $renaming, deleting: $deleting, choosingSleepTime: $choosingSleepTime,
            onDelete: { selection = nil }
        )
        .projectDialogs(chat: chat, naming: $namingProject, deleting: $deletingProject) {
            // The new project leads the list; make sure it shows.
            collapsedSections.remove(Self.projectsGroupID)
        }
        .sectionDialogs(chat: chat, naming: $namingSection, removing: $removingSection) {
            selection = nil
        }
        .sheet(item: $projectDetails) { ProjectDetailsSheet(project: $0) }
        .presentsOverChat(projectDetails != nil)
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
        .clearingWindowControls()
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
        .contextMenu {
            Button {
                onSelect()
                Task { await chat.startTemporaryChat() }
            } label: {
                Label("Temporary chat", systemImage: "timer")
            }
            // A server that keeps sections can take a new one, as from the web app's Organize menu.
            if chat.sidebarSections.confirmed != nil {
                Button {
                    namingSection = SectionNaming()
                } label: {
                    Label("New section…", systemImage: "plus")
                }
            }
        }
        .padding(.horizontal, 8)
    }

    /// Starts picking chats to archive or delete together, or stops.
    @ViewBuilder
    private var selectButton: some View {
        if selection != nil || !chat.listedThreads.isEmpty {
            Button {
                withAnimation(.snappy(duration: 0.2)) { selection = selection == nil ? [] : nil }
            } label: {
                Text(selection == nil ? "Select" : "Cancel")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.primary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 8)
            .accessibilityLabel(selection == nil ? "Select chats" : "Cancel selection")
        }
    }

    private func selectionBar(_ selection: Set<String>) -> some View {
        let chosen = selectedRows(selection)
        let shown = selectableRows
        let allSelected = !shown.isEmpty && shown.allSatisfy { selection.contains($0.id) }
        return SidebarSelectionBar(
            count: chosen.count,
            allSelected: allSelected,
            onSelectAll: {
                self.selection = allSelected
                    ? selection.subtracting(shown.map(\.id))
                    : selection.union(shown.map(\.id))
            },
            onArchive: {
                self.selection = nil
                Task { await chat.archive(chosen.flatMap(\.panes)) }
            },
            onDelete: {
                deleting = ChatDeletion(rows: chosen)
            },
            onMarkUnread: { unread in
                self.selection = nil
                chat.setUnread(chosen.flatMap(\.panes), unread)
            },
            move: sectionMove(chosen)
        )
    }

    /// Filing the selection in a section, as a chat's own Move to does. A
    /// pinned chat counts as in none: filing it back there is how it returns.
    private func sectionMove(_ chosen: [SidebarRow]) -> SidebarSelectionBar.SectionMove? {
        guard chat.sidebarSections.confirmed != nil else { return nil }
        let filed = chosen.map { chat.isPinned($0.thread) ? nil : chat.sidebarSections.sectionID(forRow: $0.id) }
        return SidebarSelectionBar.SectionMove(
            sections: chat.sidebarSections.sections,
            current: filed.allSatisfy { $0 == filed.first } ? filed.first ?? nil : nil,
            anyFiled: filed.contains { $0 != nil },
            onMove: { sectionID in
                self.selection = nil
                chat.move(chosen, toSection: sectionID)
            },
            onNewSection: { namingSection = SectionNaming(for: chosen) }
        )
    }

    /// The selected rows still in the list, in list order.
    private func selectedRows(_ selection: Set<String>) -> [SidebarRow] {
        SidebarRow.rows(from: chat.listedThreads).filter { selection.contains($0.id) }
    }

    /// The chats Select all takes: every search hit, or every chat in the
    /// list, folded or past "Show more" included. Sleeping chats are left
    /// out, as archived and temporary ones are not listed.
    private var selectableRows: [SidebarRow] {
        let now = Date()
        let rows = isSearching ? searchRows.map(\.row) : SidebarRow.rows(from: chat.listedThreads)
        return rows.filter { !$0.isAsleep(at: now) }
    }

    private func toggleSelected(_ row: SidebarRow) {
        guard var picked = selection else { return }
        if picked.contains(row.id) { picked.remove(row.id) } else { picked.insert(row.id) }
        selection = picked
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

    /// Matching projects lead, under their own title, while not selecting.
    @ViewBuilder
    private var searchResults: some View {
        let projects = selection == nil ? projectHits : []
        if projects.isEmpty {
            chatResults
        } else {
            Section {
                ForEach(showsAllProjectHits ? projects : Array(projects.prefix(Self.projectLimit))) { project in
                    projectHit(project)
                }
                if projects.count > Self.projectLimit {
                    showMore(showsAll: showsAllProjectHits, indent: 12) {
                        withAnimation(.snappy(duration: 0.2)) { showsAllProjectHits.toggle() }
                    }
                }
            } header: {
                groupTitle("Projects")
            }
            .listSectionSeparator(.hidden)
            Section {
                chatResults
            } header: {
                groupTitle("Chats")
            }
            .listSectionSeparator(.hidden)
        }
    }

    /// Opens the project: a new chat in it, as the web app's search does.
    private func projectHit(_ project: ChatProject) -> some View {
        let selected = chat.newChatProject?.id == project.id
        return Button {
            chat.newChat(inProject: project.id)
            onSelect()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.subheadline)
                    .foregroundStyle(Theme.iconForeground)
                    .accessibilityHidden(true)
                Text(project.name)
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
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
        .accessibilityLabel("Project \(project.name)")
        .accessibilityHint("Starts a new chat in the project")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private var chatResults: some View {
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
        if chat.listedThreads.isEmpty {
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
        let groups = self.groups
        let sectionIDs = groups.leading.compactMap(\.sectionID)
        ForEach(groups.leading) { group in
            groupSection(group, among: sectionIDs)
        }
        // A server with projects keeps the group, so one can be made here.
        if !groups.projects.isEmpty || chat.hasProjects {
            projectsSection(groups.projects)
        }
        ForEach(groups.dated) { group in
            groupSection(group)
        }
        if !groups.sleeping.isEmpty {
            sleepingSection(groups.sleeping)
        }
    }

    /// Chats put to sleep, folded at the bottom, each with when it comes
    /// back and a Wake action.
    private func sleepingSection(_ rows: [SidebarRow]) -> some View {
        Section {
            if showsSleeping {
                ForEach(rows) { row in
                    sleepingRow(row)
                }
            }
        } header: {
            SidebarFoldingHeader(title: "Sleeping (\(rows.count))", collapsed: !showsSleeping) {
                withAnimation(.snappy(duration: 0.2)) { showsSleeping.toggle() }
            }
            .accessibilityLabel(rows.count == 1 ? "Sleeping, 1 chat" : "Sleeping, \(rows.count) chats")
        }
        .listSectionSeparator(.hidden)
    }

    private func sleepingRow(_ row: SidebarRow) -> some View {
        SleepingChatRow(
            title: row.thread.title,
            wakesAt: row.wakesAt,
            selected: row.panes.contains { $0.id == chat.currentThreadID },
            checked: selection.map { $0.contains(row.id) }
        ) {
            if selection != nil {
                toggleSelected(row)
            } else {
                chat.open(row.thread)
                onSelect()
            }
        }
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing) {
            if selection == nil {
                wakeButton(row)
                    .tint(Theme.primary)
            }
        }
        .contextMenu {
            if selection == nil {
                wakeButton(row)
            }
        }
    }

    private func wakeButton(_ row: SidebarRow) -> some View {
        ChatWakeButton(chat: chat, row: row)
    }

    /// `sectionIDs` are the sections the list shows, in order, for Move up
    /// and Move down.
    private func groupSection(_ group: ChatGroup, among sectionIDs: [String] = []) -> some View {
        let collapsed = group.sectionID.map(collapsedSections.contains) ?? false
        return Section {
            if !collapsed {
                ForEach(group.rows) { row in
                    self.row(for: row)
                }
                if group.rows.isEmpty, group.sectionID != nil, selection == nil {
                    Text("No chats")
                        .font(.footnote)
                        .foregroundStyle(Theme.mutedForeground)
                        .padding(.leading, 12)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
        } header: {
            if let sectionID = group.sectionID {
                if selection == nil {
                    SidebarFoldingHeader(
                        title: group.title,
                        collapsed: collapsed,
                        onToggle: { toggle(sectionID, in: &collapsedSections) },
                        menu: { sectionMenu(sectionID, among: sectionIDs) }
                    )
                } else {
                    SidebarFoldingHeader(title: group.title, collapsed: collapsed) { toggle(sectionID, in: &collapsedSections) }
                }
            } else {
                groupTitle(group.title)
            }
        }
        .listSectionSeparator(.hidden)
    }

    /// A section's long-press menu, as the web app's section options.
    @ViewBuilder
    private func sectionMenu(_ sectionID: String, among sectionIDs: [String]) -> some View {
        if let section = chat.sidebarSections.sections.first(where: { $0.id == sectionID }),
           let index = sectionIDs.firstIndex(of: sectionID) {
            Button {
                chat.newChat(inSection: sectionID)
                onSelect()
            } label: {
                Label("New chat", systemImage: "square.and.pencil")
            }
            Button {
                namingSection = SectionNaming(renaming: section)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            if index > 0 {
                Button {
                    chat.moveSection(sectionID, to: sectionIDs[index - 1], below: false)
                } label: {
                    Label("Move up", systemImage: "arrow.up")
                }
            }
            if index < sectionIDs.count - 1 {
                Button {
                    chat.moveSection(sectionID, to: sectionIDs[index + 1], below: true)
                } label: {
                    Label("Move down", systemImage: "arrow.down")
                }
            }
            Divider()
            Button(role: .destructive) {
                removingSection = section
            } label: {
                Label("Remove section", systemImage: "trash")
            }
        }
    }

    /// The projects, each with its newest chats and a button that starts a
    /// chat in it, as the web sidebar shows them.
    private func projectsSection(_ folders: [ProjectFolder]) -> some View {
        let collapsed = collapsedSections.contains(Self.projectsGroupID)
        return Section {
            if !collapsed {
                ForEach(showsAllProjects ? folders : Array(folders.prefix(Self.projectLimit))) { folder in
                    projectFolder(folder)
                }
                if folders.count > Self.projectLimit {
                    showMore(showsAll: showsAllProjects, indent: 12) {
                        withAnimation(.snappy(duration: 0.2)) { showsAllProjects.toggle() }
                    }
                }
            }
        } header: {
            HStack(spacing: 0) {
                SidebarFoldingHeader(title: "Projects", collapsed: collapsed) {
                    toggle(Self.projectsGroupID, in: &collapsedSections)
                }
                if selection == nil, chat.hasProjects {
                    Button {
                        namingProject = ProjectNaming()
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.mutedForeground)
                            .frame(minWidth: 44, minHeight: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New project")
                }
            }
        }
        .listSectionSeparator(.hidden)
    }

    /// Not a section id the server hands out, so it cannot fold a section too.
    private static let projectsGroupID = "projects:group"

    /// How many projects, most recently used first, show before "Show
    /// more", and how many chats an open project shows, as in the web app.
    private static let projectLimit = 5
    private static let projectChatLimit = 4

    private func showMore(showsAll: Bool, indent: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(showsAll ? "Show less" : "Show more")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.mutedForeground)
                .padding(.leading, indent)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private func projectFolder(_ folder: ProjectFolder) -> some View {
        let project = folder.project
        let open = !collapsedProjects.contains(project.id)
        let showsAll = expandedProjects.contains(project.id)
        ProjectFolderRow(
            name: project.name,
            open: open,
            selected: chat.newChatProject?.id == project.id,
            onToggle: { toggle(project.id, in: &collapsedProjects) },
            onNewChat: {
                chat.newChat(inProject: project.id)
                onSelect()
            }
        )
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .contextMenu {
            if selection == nil {
                Button {
                    namingProject = ProjectNaming(project)
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button {
                    projectDetails = project
                } label: {
                    Label("Project details", systemImage: "info.circle")
                }
                Divider()
                Button(role: .destructive) {
                    deletingProject = project
                } label: {
                    Label("Delete project", systemImage: "trash")
                }
            }
        }
        if open {
            ForEach(showsAll ? folder.rows : Array(folder.rows.prefix(Self.projectChatLimit))) { row in
                self.row(for: row, indented: true)
            }
            if folder.rows.isEmpty {
                Text("No chats")
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
                    .padding(.leading, ProjectFolderRow.indent + 12)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if folder.rows.count > Self.projectChatLimit {
                showMore(showsAll: showsAll, indent: ProjectFolderRow.indent + 12) {
                    toggle(project.id, in: &expandedProjects)
                }
            }
        }
    }

    private func toggle(_ id: String, in set: inout Set<String>) {
        withAnimation(.snappy(duration: 0.2)) {
            if set.contains(id) { set.remove(id) } else { set.insert(id) }
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(Theme.mutedForeground)
            .textCase(nil)
            .padding(.leading, 4)
    }

    /// `indented` sets a project's chats in under the project.
    private func row(for row: SidebarRow, snippet: String? = nil, indented: Bool = false) -> some View {
        let thread = row.thread
        let selected = row.panes.contains { $0.id == chat.currentThreadID }
        let pinned = chat.isPinned(thread)
        let replying = chat.replyingThreadIDs
        let isReplying = row.panes.contains { replying.contains($0.id) }
        let waiting = chat.approvalWaitingThreadIDs
        let isWaiting = row.panes.contains { waiting.contains($0.id) }
        let isUnread = chat.isUnread(row.panes)
        let checked = selection.map { $0.contains(row.id) }
        return Button {
            if selection != nil {
                toggleSelected(row)
            } else {
                chat.open(thread)
                onSelect()
            }
        } label: {
            HStack(spacing: 8) {
                if let checked {
                    SelectionMark(checked: checked)
                }
                if row.panes.contains(where: { chat.isCharacterChat($0) }) {
                    Image(systemName: "theatermasks")
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                        .accessibilityLabel("Character chat")
                }
                if row.isCompare {
                    CompareChatMark()
                }
                // One mark, as in the web app: a scheduled task's chat before
                // a fork, on single chats only.
                if !row.isCompare, thread.isFromScheduledTask {
                    Image(systemName: "clock")
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                        .accessibilityLabel("Chat from a scheduled task")
                } else if !row.isCompare, thread.isFork {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.caption)
                        .foregroundStyle(Theme.mutedForeground)
                        .accessibilityLabel("Forked chat")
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
                // One mark at a time: a question waiting for an answer comes
                // first, then a reply still being written, then an unread one.
                if isWaiting {
                    Image(systemName: "hand.raised.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.primary)
                        .accessibilityLabel("Waiting for approval")
                } else if isReplying {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Replying")
                } else if isUnread {
                    Image(systemName: "circle.fill")
                        .font(.system(size: unreadDotSize))
                        .foregroundStyle(Theme.primary)
                        .accessibilityLabel("Unread")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, snippet == nil ? 8 : 7)
            .frame(minHeight: 40)
            .background(
                (checked ?? selected) ? Theme.accent : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 10, style: .continuous))
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits((checked ?? selected) ? .isSelected : [])
        .padding(.leading, indented ? ProjectFolderRow.indent : 0)
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .leading) {
            if selection == nil {
                Button {
                    chat.setPinned(thread, !pinned)
                } label: {
                    Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
                }
                .tint(Theme.primary)
                .disabled(!chat.canPin(thread))
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if selection == nil {
                Button(role: .destructive) {
                    deleting = ChatDeletion(rows: [row])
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
        }
        .contextMenu {
            if selection == nil {
                Button {
                    chat.setPinned(thread, !pinned)
                } label: {
                    Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
                }
                .disabled(!chat.canPin(thread))
                Button {
                    chat.setUnread(row.panes, !isUnread)
                } label: {
                    if isUnread {
                        Label("Mark as read", systemImage: "eye")
                    } else {
                        Label("Mark as unread", systemImage: "eye.slash")
                    }
                }
                ChatSleepItems(chat: chat, row: row, replying: isReplying) { choosingSleepTime = row }
                ChatMoveMenu(
                    chat: chat, row: row,
                    onNewProject: { namingProject = ProjectNaming(moving: row.panes) },
                    onNewSection: { namingSection = SectionNaming(for: thread) }
                )
                Button {
                    renaming = ChatRename(row)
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
                    deleting = ChatDeletion(rows: [row])
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    private func archive(_ row: SidebarRow) {
        Task { await chat.archive(row.panes) }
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

}

/// The chat list's groups in the order they show: Pinned and the custom
/// sections, the projects, the dates, then the sleeping chats.
private struct SidebarGroups {
    let leading: [ChatGroup]
    let projects: [ProjectFolder]
    let dated: [ChatGroup]
    let sleeping: [SidebarRow]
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
