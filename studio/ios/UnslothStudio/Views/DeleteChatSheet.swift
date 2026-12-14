// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// Confirms deleting a chat, with the web app's switch for the chat's own
/// sandbox files: every delete offers keeping them, and the switch starts
/// from the account's "always delete chat files" setting. With `count`
/// above one it confirms a selection of chats, asked once for all of them.
/// It also confirms deleting a project, with its chats and workspace.
struct DeleteChatSheet: View {
    private let heading: String
    private let message: String
    private let filesNote: String
    let onDelete: (_ deleteFiles: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var deleteFiles: Bool

    init(title: String, count: Int = 1, deletesFiles: Bool, onDelete: @escaping (_ deleteFiles: Bool) -> Void) {
        heading = count > 1 ? "Delete \(count) chats" : "Delete chat"
        message = count > 1
            ? "This permanently deletes \(count) chats and their messages. This cannot be undone."
            : "This permanently deletes “\(title)” and its messages. This cannot be undone."
        filesNote = count > 1
            ? "Each chat's own sandbox folder is removed from disk. Files they wrote inside a project stay in that project's workspace."
            : "This chat's own sandbox folder is removed from disk. Files it wrote inside a project stay in that project's workspace."
        self.onDelete = onDelete
        _deleteFiles = State(initialValue: deletesFiles)
    }

    /// As in the web app, the workspace switch starts off for every project.
    init(project name: String, onDelete: @escaping (_ deleteFiles: Bool) -> Void) {
        heading = "Delete project"
        message = "This permanently deletes the project “\(name)” and all of its chats. This cannot be undone."
        filesNote = "The project workspace folder will be removed from disk."
        self.onDelete = onDelete
        _deleteFiles = State(initialValue: false)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(heading)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.foreground)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Theme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle(isOn: $deleteFiles) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Delete files and sandbox folder")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.foreground)
                        Text(filesNote)
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Theme.primary)
                .padding(12)
                .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(spacing: 8) {
                    Button(role: .destructive) {
                        onDelete(deleteFiles)
                        dismiss()
                    } label: {
                        Text(deleteFiles ? "Delete all" : "Delete")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(Theme.destructive, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    Button {
                        dismiss()
                    } label: {
                        Text("Cancel")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Theme.foreground)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Theme.background.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
