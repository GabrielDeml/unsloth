// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// A project in the chat list with the chats that show under it.
struct ProjectFolder: Identifiable {
    let project: ChatProject
    let rows: [SidebarRow]

    var id: String { project.id }
}

/// A group title that folds its rows away and back: a custom section, or
/// the Projects group.
struct SidebarFoldingHeader: View {
    let title: String
    let collapsed: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.mutedForeground)
                    .textCase(nil)
                    .padding(.leading, 4)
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
}

/// A project's row: tapping it folds its chats, and the pencil starts a
/// new chat in it.
struct ProjectFolderRow: View {
    /// How far a project's chats are set in under it.
    static let indent: CGFloat = 14

    let name: String
    let open: Bool
    /// The new chat on screen starts in this project.
    let selected: Bool
    let onToggle: () -> Void
    let onNewChat: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 8) {
                    Image(systemName: open ? "folder" : "folder.fill")
                        .font(.subheadline)
                        .foregroundStyle(Theme.iconForeground)
                        .accessibilityHidden(true)
                    Text(name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Project \(name)")
            .accessibilityValue(open ? "Expanded" : "Collapsed")

            Button(action: onNewChat) {
                Image(systemName: "square.and.pencil")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.iconForeground)
                    .frame(minWidth: 40, minHeight: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New chat in \(name)")
        }
        .padding(.trailing, 2)
        .background(
            selected ? Theme.accent : Color.clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A project being named: a new one, or one being renamed.
struct ProjectNaming {
    /// `nil` while making a new project.
    let project: ChatProject?
    var name: String

    init(_ project: ChatProject? = nil) {
        self.project = project
        name = project?.name ?? ""
    }
}

extension View {
    /// What the Projects group and a project's menu ask before they act: a
    /// name for a new or renamed project, and the delete confirmation.
    /// `onCreate` runs once a new project is saved.
    func projectDialogs(
        chat: ChatStore,
        naming: Binding<ProjectNaming?>,
        deleting: Binding<ChatProject?>,
        onCreate: @escaping () -> Void
    ) -> some View {
        modifier(ProjectDialogs(chat: chat, naming: naming, deleting: deleting, onCreate: onCreate))
    }
}

private struct ProjectDialogs: ViewModifier {
    let chat: ChatStore
    @Binding var naming: ProjectNaming?
    @Binding var deleting: ChatProject?
    let onCreate: () -> Void

    private var namePresented: Binding<Bool> {
        Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })
    }

    private var nameText: Binding<String> {
        Binding(get: { naming?.name ?? "" }, set: { naming?.name = $0 })
    }

    func body(content: Content) -> some View {
        let isNew = naming?.project == nil
        content
            .alert(isNew ? "New project" : "Rename project", isPresented: namePresented) {
                TextField("Project name", text: nameText)
                Button("Cancel", role: .cancel) { naming = nil }
                Button(isNew ? "Create" : "Save") { save() }
                    .disabled(nameText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .sheet(item: $deleting) { project in
                DeleteChatSheet(project: project.name) { deleteFiles in
                    Task { await chat.delete(project, deletingFiles: deleteFiles) }
                }
            }
            .presentsOverChat(naming != nil || deleting != nil)
    }

    private func save() {
        guard let naming else { return }
        self.naming = nil
        Task {
            if let project = naming.project {
                await chat.rename(project, to: naming.name)
            } else if await chat.createProject(named: naming.name) != nil {
                onCreate()
            }
        }
    }
}
