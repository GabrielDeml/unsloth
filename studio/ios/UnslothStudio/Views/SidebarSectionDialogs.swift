// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// A section being named: a new one, empty or for chats, or one being renamed.
struct SectionNaming {
    /// The chat a new section is made for.
    let thread: ChatThread?
    /// The selected chats a new section is made for.
    var rows: [SidebarRow] = []
    /// `nil` while making a new section.
    let section: SidebarSections.Section?
    var name: String

    init(for thread: ChatThread? = nil) {
        self.thread = thread
        section = nil
        name = ""
    }

    init(for rows: [SidebarRow]) {
        self.init()
        self.rows = rows
    }

    init(renaming section: SidebarSections.Section) {
        thread = nil
        self.section = section
        name = section.name
    }
}

extension View {
    /// What "New section…" and a section's menu ask before they act: a name
    /// for a new or renamed section, and the remove confirmation.
    /// `onFileRows` follows a new section made for selected chats.
    func sectionDialogs(
        chat: ChatStore,
        naming: Binding<SectionNaming?>,
        removing: Binding<SidebarSections.Section?> = .constant(nil),
        onFileRows: @escaping () -> Void = {}
    ) -> some View {
        modifier(SectionDialogs(chat: chat, naming: naming, removing: removing, onFileRows: onFileRows))
    }
}

private struct SectionDialogs: ViewModifier {
    let chat: ChatStore
    @Binding var naming: SectionNaming?
    @Binding var removing: SidebarSections.Section?
    let onFileRows: () -> Void

    private var namePresented: Binding<Bool> {
        Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })
    }

    private var nameText: Binding<String> {
        Binding(get: { naming?.name ?? "" }, set: { naming?.name = $0 })
    }

    private var removePresented: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    func body(content: Content) -> some View {
        let isNew = naming?.section == nil
        let clean = SidebarSections.cleanName(nameText.wrappedValue)
        content
            .alert(isNew ? "New section" : "Rename section", isPresented: namePresented) {
                TextField("Section name", text: nameText)
                Button("Cancel", role: .cancel) { naming = nil }
                Button(isNew ? "Create section" : "Save") { save() }
                    .disabled(clean.isEmpty || clean == naming?.section?.name)
            }
            .confirmationDialog(
                "Remove section “\(removing?.name ?? "")”?", isPresented: removePresented, titleVisibility: .visible
            ) {
                Button("Remove section", role: .destructive) {
                    if let removing { chat.removeSection(removing.id) }
                    removing = nil
                }
            } message: {
                Text("Its chats go back to the chat list.")
            }
            .presentsOverChat(naming != nil || removing != nil)
    }

    private func save() {
        guard let naming else { return }
        self.naming = nil
        if let section = naming.section {
            chat.renameSection(section.id, to: naming.name)
        } else if let thread = naming.thread {
            chat.move(thread, toNewSection: naming.name)
        } else if !naming.rows.isEmpty {
            chat.move(naming.rows, toNewSection: naming.name)
            onFileRows()
        } else {
            chat.createSection(named: naming.name)
        }
    }
}
