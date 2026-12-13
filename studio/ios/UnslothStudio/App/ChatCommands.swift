// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// What the chat screen offers to hardware keyboard shortcuts. Published by
/// `ChatScreen` for its scene; nil while the chat is not on screen.
struct ChatShellActions: Equatable {
    /// False while a sheet covers the chat.
    var isAvailable: Bool
    var isGenerating: Bool
    var sidebarVisible: Bool
    /// The layout and motion setting the actions were made for: a change
    /// replaces them, since they read both.
    var isDocked: Bool
    var reducesMotion: Bool

    var newChat: () -> Void
    var stop: () -> Void
    var searchChats: () -> Void
    var toggleSidebar: () -> Void
    var openSettings: () -> Void
    var chooseModel: () -> Void

    /// Compares the state only. The actions reach the screen's state through
    /// its storage, so an older copy still acts on the current screen; leaving
    /// them out keeps the menus from being rebuilt on every streamed token,
    /// which re-renders the chat screen.
    static func == (lhs: ChatShellActions, rhs: ChatShellActions) -> Bool {
        lhs.isAvailable == rhs.isAvailable
            && lhs.isGenerating == rhs.isGenerating
            && lhs.sidebarVisible == rhs.sidebarVisible
            && lhs.isDocked == rhs.isDocked
            && lhs.reducesMotion == rhs.reducesMotion
    }
}

/// Whether a view inside the chat screen shows a sheet, dialog or picker.
/// The screen turns the shortcuts off meanwhile, so they do not act on the
/// chat behind it.
struct ChatPresentingKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {
    /// Reports to the chat screen that this view is presenting something.
    /// Combines with what views inside it report.
    func presentsOverChat(_ isPresenting: Bool) -> some View {
        transformPreference(ChatPresentingKey.self) { $0 = $0 || isPresenting }
    }
}

private struct ChatShellKey: FocusedValueKey {
    typealias Value = ChatShellActions
}

extension FocusedValues {
    var chatShell: ChatShellActions? {
        get { self[ChatShellKey.self] }
        set { self[ChatShellKey.self] = newValue }
    }
}

/// Keyboard shortcuts for iPad hardware keyboards. They show in the overlay
/// that appears while Command is held down.
struct ChatCommands: Commands {
    @FocusedValue(\.chatShell) private var shell

    private var available: ChatShellActions? {
        guard let shell, shell.isAvailable else { return nil }
        return shell
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New chat") { available?.newChat() }
                .keyboardShortcut("n")
                .disabled(available == nil)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings") { available?.openSettings() }
                .keyboardShortcut(",")
                .disabled(available == nil)
        }
        CommandGroup(replacing: .sidebar) {
            Button(shell?.sidebarVisible == true ? "Hide sidebar" : "Show sidebar") {
                available?.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(available == nil)
        }
        CommandMenu("Chat") {
            Button("Stop generating") { available?.stop() }
                .keyboardShortcut(".")
                .disabled(available?.isGenerating != true)
            Button("Search chats") { available?.searchChats() }
                .keyboardShortcut("k")
                .disabled(available == nil)
            Button("Choose model") { available?.chooseModel() }
                .keyboardShortcut("m", modifiers: [.control, .shift])
                .disabled(available == nil)
        }
    }
}
