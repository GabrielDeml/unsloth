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
/// and Archive, Mark, Move and Delete for the selection. Archived chats get
/// Restore in place of Archive, and no Mark or Move.
struct SidebarSelectionBar: View {
    /// Filing the selection in one of the web app's sections.
    struct SectionMove {
        let sections: [SidebarSections.Section]
        /// The section every selected chat is in, if they share one.
        let current: String?
        /// Some selected chat is in a section, so they can be taken out.
        let anyFiled: Bool
        /// Files the selection in a section, or takes it out with `nil`.
        let onMove: (String?) -> Void
        let onNewSection: () -> Void
    }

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
    /// Offered when the server keeps sections.
    var move: SectionMove?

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
            // Move gets a place of its own where four fit, and otherwise
            // shares Mark's under More, so the bar never runs wider.
            ViewThatFits(in: .horizontal) {
                actions(foldsMove: false)
                actions(foldsMove: true)
            }
            .disabled(count == 0)
            .opacity(count == 0 ? 0.4 : 1)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 0.5)
        }
    }

    /// The unfolded actions keep their labels whole, so they are laid out
    /// only when every label fits.
    private func actions(foldsMove: Bool) -> some View {
        let whole = !foldsMove
        return HStack(spacing: 0) {
            action(archiveTitle, icon: archiveIcon, color: Theme.foreground, whole: whole, perform: onArchive)
            if let onMarkUnread, let move, foldsMove {
                Menu {
                    markItems(onMarkUnread)
                    Menu {
                        moveItems(move)
                    } label: {
                        Label("Move to section", systemImage: "folder")
                    }
                } label: {
                    actionLabel("More", icon: "ellipsis.circle", color: Theme.foreground, whole: whole)
                }
                .buttonStyle(.plain)
            } else {
                if let onMarkUnread {
                    Menu {
                        markItems(onMarkUnread)
                    } label: {
                        actionLabel("Mark", icon: "eye", color: Theme.foreground, whole: whole)
                    }
                    .buttonStyle(.plain)
                }
                if let move {
                    Menu {
                        moveItems(move)
                    } label: {
                        actionLabel("Move", icon: "folder", color: Theme.foreground, whole: whole)
                    }
                    .buttonStyle(.plain)
                }
            }
            action("Delete", icon: "trash", color: Theme.destructive, whole: whole, perform: onDelete)
        }
    }

    @ViewBuilder
    private func markItems(_ onMarkUnread: @escaping (Bool) -> Void) -> some View {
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
    }

    /// As a chat's own Move to › Sections.
    @ViewBuilder
    private func moveItems(_ move: SectionMove) -> some View {
        Button(action: move.onNewSection) {
            Label("New section…", systemImage: "plus")
        }
        ForEach(move.sections) { section in
            Button {
                move.onMove(section.id)
            } label: {
                if section.id == move.current {
                    Label(section.name, systemImage: "checkmark")
                } else {
                    Text(section.name)
                }
            }
        }
        if move.anyFiled {
            Button {
                move.onMove(nil)
            } label: {
                Label("Remove from section", systemImage: "folder.badge.minus")
            }
        }
    }

    private func action(
        _ title: String, icon: String, color: Color, whole: Bool, perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            actionLabel(title, icon: icon, color: color, whole: whole)
        }
        .buttonStyle(.plain)
    }

    private func actionLabel(_ title: String, icon: String, color: Color, whole: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(color)
            .lineLimit(1)
            // A whole label takes at least its own width, so a long one is
            // not cut short to give each action the same share.
            .fixedSize(horizontal: whole, vertical: false)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }
}
