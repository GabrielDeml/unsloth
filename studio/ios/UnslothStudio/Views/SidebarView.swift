// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The chat list drawer: brand lockup, new chat, search, threads by recency.
struct SidebarView: View {
    @Environment(AppModel.self) private var app

    /// Whether the drawer is on screen.
    var isOpen: Bool
    var onSelect: () -> Void
    var onSettings: () -> Void
    var onOpenStudio: () -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var renaming: ChatThread?
    @State private var renameText = ""
    @State private var deleting: ChatThread?

    private var chat: ChatStore { app.chat }

    private var sections: [(title: String, threads: [ChatThread])] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let visible = needle.isEmpty
            ? chat.threads
            : chat.threads.filter { $0.title.localizedCaseInsensitiveContains(needle) }

        let calendar = Calendar.current
        let now = Date()
        var buckets: [String: [ChatThread]] = [:]
        let order = ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"]
        for thread in visible {
            let key: String
            if calendar.isDateInToday(thread.updatedAt) {
                key = order[0]
            } else if calendar.isDateInYesterday(thread.updatedAt) {
                key = order[1]
            } else {
                let days = calendar.dateComponents([.day], from: thread.updatedAt, to: now).day ?? 99
                key = days < 7 ? order[2] : (days < 30 ? order[3] : order[4])
            }
            buckets[key, default: []].append(thread)
        }
        return order.compactMap { key in
            buckets[key].map { (key, $0) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            newChatButton
            searchField
            threadList
            footer
        }
        .background(Theme.sidebar.ignoresSafeArea())
        .onChange(of: isOpen) { _, open in
            // However the drawer closes, the keyboard goes with it.
            if !open { searchFocused = false }
        }
        .alert("Rename chat", isPresented: renamePresented) {
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let thread = renaming {
                    Task { await chat.rename(thread, to: renameText) }
                }
                renaming = nil
            }
        }
        .confirmationDialog(
            "Delete this chat?",
            isPresented: deletePresented,
            titleVisibility: .visible,
            presenting: deleting
        ) { thread in
            Button("Delete", role: .destructive) {
                Task { await chat.delete(thread) }
            }
        } message: { thread in
            Text("“\(thread.title)” will be removed from the server for every device.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image("Logo")
                .resizable()
                .frame(width: 30, height: 30)
                .clipShape(Circle())
            Text("unsloth")
                .font(.system(size: 21, weight: .semibold, design: .rounded))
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
                    .font(.system(size: 16, weight: .medium))
                Text("New chat")
                    .font(.body.weight(.medium))
                Spacer()
            }
            .foregroundStyle(Theme.foreground)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chat.isGenerating)
        .padding(.horizontal, 8)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.mutedForeground)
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
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var threadList: some View {
        List {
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
            ForEach(sections, id: \.title) { section in
                Section {
                    ForEach(section.threads) { thread in
                        row(for: thread)
                    }
                } header: {
                    Text(section.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.mutedForeground)
                        .textCase(nil)
                        .padding(.leading, 4)
                }
                .listSectionSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 40)
        .refreshable { await chat.refreshThreads() }
    }

    private func row(for thread: ChatThread) -> some View {
        let selected = thread.id == chat.currentThreadID
        return Button {
            chat.open(thread)
            onSelect()
        } label: {
            Text(thread.title)
                .font(.subheadline)
                .foregroundStyle(Theme.foreground)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(
                    selected ? Theme.accent : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleting = thread
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                Task { await chat.archive(thread) }
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(Theme.mutedForeground)
        }
        .contextMenu {
            Button {
                beginRename(thread)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button {
                Task { await chat.archive(thread) }
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            Button(role: .destructive) {
                deleting = thread
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Button(action: onOpenStudio) {
                HStack(spacing: 10) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 16, weight: .medium))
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
                        .font(.system(size: 12, weight: .semibold))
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
                    .font(.system(size: 16, weight: .medium))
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

    private func beginRename(_ thread: ChatThread) {
        renameText = thread.title
        renaming = thread
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var deletePresented: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
}
