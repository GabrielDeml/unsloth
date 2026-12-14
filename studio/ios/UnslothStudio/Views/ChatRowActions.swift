// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Moves the row into a project or out of it, and files it in one of
/// the web app's sections or takes it out, as the web app's "Move to".
/// Shared by the chat list and the open chat's menu.
struct ChatMoveMenu: View {
    let chat: ChatStore
    let row: SidebarRow
    /// Asks for the name of a new project to move the chat into.
    let onNewProject: () -> Void
    /// Asks for the name of a new section to move the chat into.
    let onNewSection: () -> Void

    var body: some View {
        let thread = row.thread
        let sections = chat.sidebarSections.sections
        let currentProject = thread.projectID
        // The most recently used projects, as many as the web app offers.
        let projects = ChatProject.byActivity(chat.projects, threads: chat.threads)
            .filter { $0.id != currentProject }
            .prefix(12)
        let canMove = chat.canMoveToProject(thread)
        // A server that keeps sections can take a new one.
        let hasSections = chat.sidebarSections.confirmed != nil
        // A server with projects can take a new one.
        if hasSections || (chat.hasProjects && canMove) {
            // A pinned chat shows in Pinned, not its section, as in the web
            // app; filing it back there is how it returns.
            let currentSection = chat.isPinned(thread) ? nil : chat.sidebarSections.sectionID(forRow: thread.rowID)
            Menu {
                if chat.hasProjects, canMove {
                    Section("Projects") {
                        Button(action: onNewProject) {
                            Label("New project…", systemImage: "plus")
                        }
                        ForEach(projects) { project in
                            Button {
                                chat.move(row.panes, toProject: project.id)
                            } label: {
                                Label(project.name, systemImage: "folder")
                            }
                        }
                        if currentProject != nil {
                            Button {
                                chat.move(row.panes, toProject: nil)
                            } label: {
                                let name = chat.project(id: currentProject)?.name
                                Label(
                                    name.map { "Remove from \($0)" } ?? "Remove from project",
                                    systemImage: "folder.badge.minus"
                                )
                            }
                        }
                    }
                }
                if hasSections {
                    Section("Sections") {
                        Button(action: onNewSection) {
                            Label("New section…", systemImage: "plus")
                        }
                        ForEach(sections) { section in
                            Button {
                                chat.move(thread, toSection: section.id)
                            } label: {
                                if section.id == currentSection {
                                    Label(section.name, systemImage: "checkmark")
                                } else {
                                    Text(section.name)
                                }
                            }
                        }
                        if currentSection != nil {
                            Button {
                                chat.move(thread, toSection: nil)
                            } label: {
                                Label("Remove from section", systemImage: "folder.badge.minus")
                            }
                        }
                    }
                }
            } label: {
                Label("Move to", systemImage: "folder")
            }
        }
    }
}

struct ChatWakeButton: View {
    let chat: ChatStore
    let row: SidebarRow

    var body: some View {
        Button {
            chat.wake(row)
        } label: {
            Label("Wake", systemImage: "sun.max")
        }
    }
}

/// Wake for a sleeping chat, else the Sleep submenu on a server that can
/// put chats to sleep.
struct ChatSleepItems: View {
    let chat: ChatStore
    let row: SidebarRow
    let replying: Bool
    let onCustom: () -> Void

    var body: some View {
        if row.isAsleep(at: Date()) {
            ChatWakeButton(chat: chat, row: row)
        } else if chat.canSleep(row) {
            SleepMenu(
                offersReplyEnd: replying && !row.isCompare,
                onSleep: { chat.sleep(row, $0) },
                onCustom: onCustom
            )
        }
    }
}

/// A row being renamed, with the title typed so far.
struct ChatRename {
    let row: SidebarRow
    var title: String

    init(_ row: SidebarRow) {
        self.row = row
        title = row.thread.title
    }
}

/// Rows waiting on the delete confirmation: one chat, or a selection.
struct ChatDeletion: Identifiable {
    let rows: [SidebarRow]
    var id: [String] { rows.map(\.id) }
}

extension View {
    /// What a chat's menu asks before it acts: the new title, the delete
    /// confirmation with its files choice, and a custom time to sleep until.
    /// `onDelete` runs once a delete is confirmed.
    func chatRowDialogs(
        chat: ChatStore,
        renaming: Binding<ChatRename?>,
        deleting: Binding<ChatDeletion?>,
        choosingSleepTime: Binding<SidebarRow?>,
        onDelete: @escaping () -> Void = {}
    ) -> some View {
        modifier(ChatRowDialogs(
            chat: chat, renaming: renaming, deleting: deleting,
            choosingSleepTime: choosingSleepTime, onDelete: onDelete
        ))
    }
}

private struct ChatRowDialogs: ViewModifier {
    let chat: ChatStore
    @Binding var renaming: ChatRename?
    @Binding var deleting: ChatDeletion?
    @Binding var choosingSleepTime: SidebarRow?
    let onDelete: () -> Void

    private var renamePresented: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var renameText: Binding<String> {
        Binding(get: { renaming?.title ?? "" }, set: { renaming?.title = $0 })
    }

    func body(content: Content) -> some View {
        content
            .alert("Rename chat", isPresented: renamePresented) {
                TextField("Title", text: renameText)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Save") {
                    if let rename = renaming {
                        // Both panes of a compare chat carry its name.
                        Task {
                            for pane in rename.row.panes { await chat.rename(pane, to: rename.title) }
                        }
                    }
                    renaming = nil
                }
            }
            .sheet(item: $deleting) { deletion in
                DeleteChatSheet(
                    title: deletion.rows.first?.thread.title ?? "",
                    count: deletion.rows.count,
                    deletesFiles: chat.deletesChatFilesByDefault
                ) { deleteFiles in
                    onDelete()
                    Task { await chat.delete(deletion.rows.flatMap(\.panes), deletingFiles: deleteFiles) }
                }
            }
            .sheet(item: $choosingSleepTime) { row in
                SleepUntilSheet { date in chat.sleep(row, .until(date)) }
            }
            .presentsOverChat(renaming != nil || deleting != nil || choosingSleepTime != nil)
    }
}
