// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The composer's Tools button: switches the server's tools on and off for
/// the next messages and picks how their calls are approved. Lit, with a
/// count, while any tool is on.
struct ComposerToolsMenu: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let chat = app.chat
        let tools = chat.tools
        let count = chat.activeToolCount + (chat.researchArmedHere ? 1 : 0)
        Menu {
            Section {
                if chat.canSearchWeb {
                    Toggle(isOn: Binding(
                        get: { chat.settings.webSearchEnabled },
                        set: { chat.settings.webSearchEnabled = $0 }
                    )) {
                        Label("Web search", systemImage: "globe")
                    }
                }
                if chat.canRunCode {
                    Toggle(isOn: Binding(get: { tools.codeEnabled }, set: { tools.codeEnabled = $0 })) {
                        Label("Code", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
                if chat.canMakeImages {
                    Toggle(isOn: Binding(get: { tools.imagesEnabled }, set: { tools.imagesEnabled = $0 })) {
                        Label("Images", systemImage: "photo")
                    }
                }
                if chat.canFetchPages {
                    Toggle(isOn: Binding(get: { tools.webFetchEnabled }, set: { tools.webFetchEnabled = $0 })) {
                        Label("Fetch pages", systemImage: "arrow.down.doc")
                    }
                }
                if chat.canUseMCP {
                    Toggle(isOn: Binding(get: { tools.mcpEnabled }, set: { tools.mcpEnabled = $0 })) {
                        Label("MCP servers", systemImage: "server.rack")
                    }
                }
                if chat.canDeepResearchHere {
                    Toggle(isOn: Binding(get: { chat.research.armed }, set: { chat.research.armed = $0 })) {
                        Label("Deep research", systemImage: "binoculars")
                    }
                }
                if chat.canChooseRetrieval {
                    Picker(selection: Binding(get: { chat.openChatRetrieval }, set: { chat.setRetrieval($0) })) {
                        Text("Off").tag(RetrievalChoice.off)
                        Text("This chat's documents").tag(RetrievalChoice.thread)
                        ForEach(tools.knowledgeBases ?? []) { base in
                            Text(base.name).tag(RetrievalChoice.knowledgeBase(base.id))
                        }
                    } label: {
                        Label("Retrieval", systemImage: "doc.text.magnifyingglass")
                    }
                    .pickerStyle(.menu)
                }
            }
            Picker(selection: Binding(get: { chat.openChatPermissionMode }, set: { chat.setPermissionMode($0) })) {
                ForEach(ToolPermissionMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            } label: {
                Label("Approvals", systemImage: "hand.raised")
            }
            .pickerStyle(.menu)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "wrench.and.screwdriver")
                if count > 0 {
                    Text(count, format: .number)
                        .monospacedDigit()
                }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .foregroundStyle(count > 0 ? Theme.primary : Theme.iconForeground)
            .background(count > 0 ? Theme.primary.opacity(0.14) : Theme.secondary, in: Capsule())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Tools")
        .accessibilityValue(count == 0 ? "Off" : "\(count) on")
    }
}
