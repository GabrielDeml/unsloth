// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The composer's Tools button: switches the server's tools on and off for
/// the open chat's next messages and picks how their calls are approved.
/// Lit, with a count, while any tool is on.
struct ComposerToolsMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openChatInStudio) private var openChatInStudio
    @State private var showMCPServers = false
    @State private var showSkills = false
    @State private var showRetrievalSettings = false
    /// The chat whose documents sheet is open.
    @State private var documentsThread: String?

    var body: some View {
        let chat = app.chat
        let tools = chat.tools
        let count = chat.activeToolCount + (chat.researchArmedHere ? 1 : 0)
        Menu {
            Section {
                if chat.canSearchWeb {
                    Toggle(isOn: toolBinding(.webSearch)) {
                        Label("Web search", systemImage: "globe")
                    }
                    if chat.isToolOnHere(.webSearch) {
                        Toggle(isOn: Binding(
                            get: { chat.accountChatDefaults.searchImages },
                            set: { on in Task { await chat.setSearchImages(on) } }
                        )) {
                            Label("Images from web search", systemImage: "photo.on.rectangle")
                        }
                    }
                }
                if chat.canRunCode {
                    Toggle(isOn: toolBinding(.code)) {
                        Label("Code", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
                if chat.canMakeImages {
                    Toggle(isOn: toolBinding(.images)) {
                        Label("Images", systemImage: "photo")
                    }
                }
                if chat.canFetchPages {
                    Toggle(isOn: toolBinding(.webFetch)) {
                        Label("Fetch pages", systemImage: "arrow.down.doc")
                    }
                }
                if chat.canUseMCP {
                    Toggle(isOn: toolBinding(.mcp)) {
                        Label("MCP", systemImage: "server.rack")
                    }
                }
                if tools.computerUseReady {
                    let problem = chat.computerUseProblem
                    // Shown as saved, so it can still be switched off (the
                    // web app's pill) while this model can't use it.
                    Toggle(isOn: Binding(
                        get: { tools.computerUseEnabled },
                        set: { chat.setComputerUse($0) }
                    )) {
                        Label("Computer use", systemImage: "cursorarrow.rays")
                        if let problem { Text(problem) }
                    }
                    .disabled(problem != nil && !tools.computerUseEnabled)
                } else if tools.computerUseAvailable, let openChatInStudio {
                    // Switched on, with the system's permissions, in Full Studio's settings.
                    Button { openChatInStudio(nil) } label: {
                        Label("Computer use", systemImage: "cursorarrow.rays")
                        Text("Off. Turn it on in Full Studio's settings.")
                    }
                }
                if chat.canDeepResearchHere {
                    Toggle(isOn: toolBinding(.deepResearch)) {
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
                    if chat.retrievalRunsHere {
                        Button { showRetrievalSettings = true } label: {
                            Label("Retrieval settings", systemImage: "gearshape")
                        }
                    }
                    // A chat not saved yet has no documents to add to.
                    if chat.openChatRetrieval == .thread, let thread = chat.currentThread,
                       !chat.unsyncedThreadIDs.contains(thread.id) {
                        Button { documentsThread = thread.id } label: {
                            Label("Files for this chat", systemImage: "doc.on.doc")
                        }
                    }
                }
            }
            if chat.canSearchWeb, tools.mcpServers != nil || !tools.skills.isEmpty {
                Section {
                    if tools.mcpServers != nil {
                        Button { showMCPServers = true } label: {
                            Label("MCP servers", systemImage: "slider.horizontal.3")
                        }
                    }
                    if !tools.skills.isEmpty {
                        Button { showSkills = true } label: {
                            Label("Skills", systemImage: "scroll")
                        }
                    }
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
        .sheet(isPresented: $showMCPServers) { MCPServersSheet() }
        .sheet(isPresented: $showSkills) { SkillsSheet() }
        .sheet(isPresented: $showRetrievalSettings) { RetrievalSettingsSheet() }
        .sheet(isPresented: Binding(get: { documentsThread != nil }, set: { if !$0 { documentsThread = nil } })) {
            if let documentsThread { ThreadDocumentsSheet(threadID: documentsThread) }
        }
    }

    /// The open chat's switch, or this device's when no chat is open.
    private func toolBinding(_ tool: ToolSwitch) -> Binding<Bool> {
        Binding(get: { app.chat.isToolOnHere(tool) }, set: { app.chat.setTool(tool, on: $0) })
    }
}
