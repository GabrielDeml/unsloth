// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The circle at the start of a chat row while chats are being selected.
struct SelectionMark: View {
    let checked: Bool

    var body: some View {
        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
            .font(.body)
            .foregroundStyle(checked ? Theme.primary : Theme.mutedForeground)
            .accessibilityHidden(true)
    }
}

/// Takes the footer's place while chats are selected: how many, Select all,
/// and Archive, Mark and Delete for the selection. Archived chats get Restore
/// in place of Archive, and no Mark.
struct SidebarSelectionBar: View {
    let count: Int
    /// Every chat on screen is selected, so the button clears them instead.
    let allSelected: Bool
    let onSelectAll: () -> Void
    let onArchive: () -> Void
    let onDelete: () -> Void
    var archiveTitle = "Archive"
    var archiveIcon = "archivebox"
    /// "Mark as unread" (true) and "Mark as read" (false), as the web app's
    /// selection menu offers them.
    var onMarkUnread: ((Bool) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(count == 0 ? "No chats selected" : count == 1 ? "1 chat selected" : "\(count) chats selected")
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(action: onSelectAll) {
                    Text(allSelected ? "Deselect all" : "Select all")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.primary)
                        .lineLimit(1)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
            }
            .padding(.horizontal, 18)
            HStack(spacing: 0) {
                action(archiveTitle, icon: archiveIcon, color: Theme.foreground, perform: onArchive)
                if let onMarkUnread {
                    Menu {
                        Button {
                            onMarkUnread(false)
                        } label: {
                            Label("Mark as read", systemImage: "eye")
                        }
                        Button {
                            onMarkUnread(true)
                        } label: {
                            Label("Mark as unread", systemImage: "eye.slash")
                        }
                    } label: {
                        actionLabel("Mark", icon: "eye", color: Theme.foreground)
                    }
                    .buttonStyle(.plain)
                }
                action("Delete", icon: "trash", color: Theme.destructive, perform: onDelete)
            }
            .disabled(count == 0)
            .opacity(count == 0 ? 0.4 : 1)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 0.5)
        }
    }

    private func action(_ title: String, icon: String, color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            actionLabel(title, icon: icon, color: color)
        }
        .buttonStyle(.plain)
    }

    private func actionLabel(_ title: String, icon: String, color: Color) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(color)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }
}
