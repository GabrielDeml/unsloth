// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// One tool call in a reply: a compact row that says what ran and how it
/// went, opening to show what went in and what came out. Asks for approval
/// while the server holds the call, and shows the images the call produced.
struct ToolCallCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openChatInStudio) private var openChatInStudio
    let call: ToolCall
    /// The reply is still being written, so a call without a result is running.
    let isStreaming: Bool
    /// The chat the call ran in, which owns any task it left running.
    var threadID: String?

    @State private var expanded = false
    @State private var background = BackgroundTaskLookup.loading
    @State private var showingApp = false
    @State private var handingOff = false
    @State private var managingMemory = false

    private enum Phase {
        case waiting, running, done, failed, declined, stopped
    }

    /// The server is holding this call until the user allows or denies it.
    private var needsApproval: Bool {
        guard let approvalID = call.approvalID, call.result == nil else { return false }
        return !app.chat.decidedApprovals.contains(approvalID)
    }

    private var phase: Phase {
        if needsApproval { return .waiting }
        guard call.result != nil else { return isStreaming ? .running : .stopped }
        switch call.outcome {
        case .failed?: return .failed
        case .declined?: return .declined
        default: return .done
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if needsApproval {
                ToolApprovalCard(call: call)
            } else if phase == .running, !expanded, !call.liveOutput.isEmpty {
                ToolTextBox(title: "Output", text: call.liveOutput, followsTail: true)
            }
            if call.name == "render_html", phase != .waiting, phase != .declined, let code = call.canvasCode {
                CanvasCard(code: code, title: call.canvasTitle)
            }
            if expanded, call.name == "update_memory" {
                memoryDetails
                    .transition(.opacity)
            } else if expanded {
                details
                    .transition(.opacity)
            }
            if let threadID, let label = backgroundLabel {
                BackgroundTaskPanel(
                    threadID: threadID,
                    label: label,
                    handoffOutput: BackgroundHandoff.output(of: call.result ?? ""),
                    expanded: expanded,
                    lookup: $background
                )
            }
            let images = call.images
            if !images.isEmpty {
                let edit = imageEdit
                ToolImagesView(images: images, callID: call.id, imageEdit: edit)
                if let edit { editImageButton(edit) }
            }
            let files = call.createdFiles
            ForEach(files.filter(SandboxVideoView.plays)) { file in
                SandboxVideoView(file: file, callID: call.id)
            }
            if !files.isEmpty {
                SandboxFilesRow(files: files)
            }
            if call.name.hasPrefix("mcp__"), call.resultObject?["ui"]["resourceUri"].string != nil {
                interactiveViewRow
            }
        }
        // A new call in this place starts with nothing known about its task.
        .onChange(of: call.id) { background = .loading }
    }

    // MARK: Header

    private var header: some View {
        let summary = ToolSummary(
            call: call,
            inProgress: phase == .running || phase == .waiting,
            didRun: phase != .declined && phase != .stopped,
            asking: phase == .waiting
        )
        return Button {
            withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: summary.icon)
                    .font(.caption.weight(.medium))
                    .frame(minWidth: 16)
                    .accessibilityHidden(true)
                (Text(summary.title).font(.subheadline.weight(.medium))
                    + Text(summary.detail.map { "  \($0)" } ?? "").font(.footnote.monospaced()))
                    .lineLimit(1)
                    .truncationMode(.tail)
                statusMark
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.mutedForeground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(statusText ?? "")
        .accessibilityHint(expanded ? "Hides the details" : "Shows the details")
    }

    @ViewBuilder
    private var statusMark: some View {
        switch phase {
        case .running:
            ProgressView().controlSize(.mini).accessibilityHidden(true)
        case .failed:
            Label("Failed", systemImage: "exclamationmark.circle.fill")
                .labelStyle(.iconOnly)
                .font(.caption)
                .foregroundStyle(Theme.destructive)
        case .declined, .stopped:
            Text(statusText ?? "")
                .font(.caption)
                .foregroundStyle(Theme.mutedForeground)
                .fixedSize()
        case .waiting, .done:
            EmptyView()
        }
    }

    private var statusText: String? {
        switch phase {
        case .waiting: return "Waiting for approval"
        case .running: return "In progress"
        case .failed: return "Failed"
        case .declined: return "Not run"
        case .stopped: return "Stopped"
        case .done: return nil
        }
    }

    // MARK: Image edit

    /// A picture OpenAI made in the open chat can be changed by the next
    /// message, as in the web app's image viewer.
    private var imageEdit: ImageEditReference? {
        guard phase == .done, let threadID, threadID == app.chat.currentThreadID else { return nil }
        return ImageEditReference(call: call, threadID: threadID)
    }

    private func editImageButton(_ edit: ImageEditReference) -> some View {
        Button {
            app.chat.editImage(edit)
        } label: {
            Label("Edit image", systemImage: "pencil")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.foreground)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 34)
                .background(Theme.secondary, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Your next message describes the change")
    }

    // MARK: Interactive view

    /// The MCP App view opens in a sheet, which can also hand the chat to
    /// Full Studio, where the card shows the view inline.
    @ViewBuilder
    private var interactiveViewRow: some View {
        if let threadID {
            Button {
                showingApp = true
            } label: {
                Label("Open interactive view", systemImage: "macwindow")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.foreground)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(minHeight: 34)
                    .background(Theme.secondary, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the view this tool returned")
            // Full Studio opens once the sheet is gone, not over it.
            .sheet(isPresented: $showingApp, onDismiss: {
                if handingOff, let openChatInStudio { openChatInStudio(threadID) }
                handingOff = false
            }) {
                MCPAppSheet(
                    call: call,
                    threadID: threadID,
                    openInStudio: openChatInStudio == nil ? nil : {
                        handingOff = true
                        showingApp = false
                    }
                )
            }
            .presentsOverChat(showingApp)
        }
    }

    // MARK: Details

    /// What was remembered or forgotten, in words, as the web app shows it.
    @ViewBuilder
    private var memoryDetails: some View {
        let fact = ToolSummary.memoryFact(of: call)
        let note = ToolSummary.memoryNote(of: call)
        if let fact {
            Text(fact)
                .font(.subheadline)
                .foregroundStyle(Theme.foreground)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let note {
            Text(note)
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
        } else if fact == nil {
            Text(phase == .running ? "Nothing to show yet." : "This call returned nothing.")
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
        }
        if ToolSummary.memoryCanBeManaged(call) {
            Button("Manage memories") { managingMemory = true }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.link)
                .buttonStyle(.plain)
                .accessibilityHint("Opens Settings › Memory")
                .sheet(isPresented: $managingMemory) {
                    NavigationStack {
                        MemorySettingsView(projectID: memoryProjectID)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { managingMemory = false }
                                }
                            }
                    }
                }
                .presentsOverChat(managingMemory)
        }
    }

    /// The project a project-scoped memory was saved for, so its memories open.
    private var memoryProjectID: String {
        guard call.argument("scope") == "project", let threadID else { return "" }
        return app.chat.threads.first { $0.id == threadID }?.projectID ?? ""
    }

    /// The task a finished Python or terminal call left running on the
    /// server, while the server can say how it is doing.
    private var backgroundLabel: String? {
        guard threadID != nil, background != .unsupported else { return nil }
        return call.backgroundTaskLabel
    }

    /// The web page a search or page read opened, when it is one to follow.
    private var pageLink: URL? {
        guard call.name == "web_search" || call.name == "web_fetch",
              let text = call.argument("url"), let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil
        else { return nil }
        return url
    }

    @ViewBuilder
    private var details: some View {
        let input = ToolSummary.fullInput(of: call)
        let knowledge = call.knowledgeResult
        // The background panel shows the output itself.
        let raw = backgroundLabel != nil ? "" : knowledge?.text ?? call.result ?? call.liveOutput
        let output = call.name == "computer" ? ToolCall.plainComputerResult(raw) : raw
        let sources = knowledge?.sources ?? []
        if input.isEmpty, output.isEmpty, sources.isEmpty, backgroundLabel == nil {
            Text(phase == .running ? "Nothing to show yet." : "This call returned nothing.")
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
        }
        if call.name == "computer", phase != .waiting, let why = call.computerWhy {
            Text(why)
                .font(.subheadline)
                .foregroundStyle(Theme.foreground)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let page = pageLink {
            ToolLinkBox(title: ToolSummary.inputTitle(of: call), url: page)
        } else if !input.isEmpty, let cell = ToolSummary.codeCell(of: call) {
            CodeBlockView(language: cell.language, code: input, fileName: cell.fileName)
        } else if !input.isEmpty {
            ToolTextBox(title: ToolSummary.inputTitle(of: call), text: input)
        }
        // A web search's pages as chips and its pictures as a strip, as the
        // web app's card shows them in place of the raw result.
        let pages = call.name == "web_search" || call.name == "web_fetch"
            ? SourceLink.parse(searchResult: call.searchResultText ?? "") : []
        let pictures = call.searchImages
        if !sources.isEmpty {
            KnowledgeSourcesView(results: KnowledgeResults(sources: sources))
        } else if !pages.isEmpty {
            SourcesRow(sources: pages)
            if !pictures.isEmpty { SearchImageStrip(images: pictures) }
        } else {
            if !pictures.isEmpty { SearchImageStrip(images: pictures) }
            if !output.isEmpty {
                ToolTextBox(
                    title: phase == .failed ? "Error" : "Output", text: output, followsTail: call.result == nil,
                    copyable: call.result != nil && ["python", "terminal", "code_execution"].contains(call.name)
                )
            }
        }
    }
}

// MARK: - Groups

/// A run of tool calls in a reply folded under one "N tool calls" row, as
/// the web app folds them, so a long agent run does not bury the answer. A
/// call waiting for approval keeps the group open; one running or failed
/// opens it until the user closes it.
struct ToolCallGroup: View {
    @Environment(AppModel.self) private var app
    let calls: [ToolCall]
    let isStreaming: Bool
    var threadID: String?
    /// Nothing follows the run yet, so the next round's calls may join it.
    var endsReply = false

    /// Set once the user opens or closes the group.
    @State private var userOpen: Bool?

    private var awaitsApproval: Bool {
        calls.contains { call in
            guard let approvalID = call.approvalID, call.result == nil else { return false }
            return !app.chat.decidedApprovals.contains(approvalID)
        }
    }

    private var isRunning: Bool { isStreaming && calls.contains { $0.result == nil } }
    private var hasFailure: Bool { calls.contains { $0.outcome == .failed } }
    /// A streaming run stays open between rounds rather than closing and
    /// reopening with each round's calls.
    private var isOpen: Bool {
        awaitsApproval || (userOpen ?? (isRunning || (isStreaming && endsReply) || hasFailure))
    }

    var body: some View {
        let open = isOpen
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { userOpen = !open }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.caption.weight(.medium))
                        .frame(minWidth: 16)
                        .accessibilityHidden(true)
                    Text("\(calls.count) tool calls")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if isRunning {
                        ProgressView().controlSize(.mini).accessibilityHidden(true)
                    } else if hasFailure {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.destructive)
                            .accessibilityHidden(true)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Theme.mutedForeground)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isRunning ? "In progress" : hasFailure ? "A call failed" : "")
            .accessibilityHint(open ? "Hides the tool calls" : "Shows the tool calls")

            if open {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(calls.enumerated()), id: \.offset) { _, call in
                        ToolCallCard(call: call, isStreaming: isStreaming, threadID: threadID)
                    }
                }
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.border)
                        .frame(width: 2)
                }
                .transition(.opacity)
            }
        }
        // A call the user allows runs in view, even in a group they closed.
        .onChange(of: awaitsApproval) { _, waiting in
            if waiting { userOpen = nil }
        }
    }
}

// MARK: - What a call is

/// The words and symbol a tool call is shown with.
struct ToolSummary {
    var icon: String
    var title: String
    var detail: String?

    /// `didRun` is false for a call that was denied or cut off, which is
    /// named for what it was rather than as something that happened.
    /// `asking`: the call waits for the user's answer.
    init(call: ToolCall, inProgress: Bool, didRun: Bool = true, asking: Bool = false) {
        func tense(_ running: String, _ done: String, _ never: String) -> String {
            inProgress ? running : didRun ? done : never
        }
        switch call.name {
        case "web_search", "web_fetch":
            if let url = call.argument("url") {
                icon = "link"
                title = tense("Reading", "Read", "Page")
                detail = URL(string: url)?.host() ?? url
            } else if call.isImageOnlySearch, let label = call.imageQueryLabel {
                icon = "photo.on.rectangle"
                title = inProgress ? "Finding images for" : !didRun ? "Image search"
                    : call.foundSearchImages ? "Found images for" : "No images for"
                detail = label
            } else {
                icon = "globe"
                title = tense("Searching", "Searched", "Search")
                let query = call.argument("query") ?? call.argument("q")
                if let query, !inProgress, call.foundSearchImages, let label = call.imageQueryLabel {
                    detail = "\(query) · images for \(label)"
                } else {
                    detail = query
                }
            }
        case "code_execution":
            // A provider's own sandbox: Anthropic's and OpenAI's shell and file
            // tools, or Gemini's Python.
            if call.argument("kind") == "text_editor" {
                icon = "doc.text"
                switch call.argument("command") {
                case "view": title = tense("Viewing", "Viewed", "View")
                case "create": title = tense("Writing", "Wrote", "Write")
                case "str_replace": title = tense("Editing", "Edited", "Edit")
                default: title = tense("Running a file operation", "File operation", "File operation")
                }
                detail = call.argument("path")
            } else if let code = call.argument("code") {
                icon = "chevron.left.forwardslash.chevron.right"
                title = tense("Running code", "Ran code", "Code")
                detail = Self.firstLine(code)
            } else {
                icon = "terminal"
                title = tense("Running a command", "Ran a command", "Command")
                detail = Self.firstLine(call.argument("command"))
            }
        case "python":
            icon = "chevron.left.forwardslash.chevron.right"
            title = tense("Running Python", "Ran Python", "Python")
            detail = Self.firstLine(call.argument("code"))
        case "terminal":
            icon = "terminal"
            title = tense("Running a command", "Ran a command", "Command")
            detail = Self.firstLine(call.argument("command"))
        case "edit_file":
            icon = "pencil"
            title = tense("Editing", "Edited", "Edit")
            detail = call.argument("path")
        case "view_image":
            icon = "photo"
            title = tense("Looking at", "Looked at", "Image")
            detail = call.argument("path")
        case "search_knowledge_base":
            icon = "doc.text.magnifyingglass"
            title = tense("Searching documents", "Searched documents", "Document search")
            detail = call.argument("query")
        case "deep_research":
            icon = "binoculars"
            title = tense("Starting deep research", "Started deep research", "Deep research")
            detail = Self.firstLine(call.argument("question"))
        case "read_skill", "create_skill":
            icon = "book"
            title = call.name == "read_skill"
                ? tense("Reading a skill", "Read a skill", "Skill")
                : tense("Writing a skill", "Wrote a skill", "Skill")
            detail = call.argument("name")
        case "studio_load_skill":
            icon = "book"
            let loaded = call.result?.hasPrefix("Complete SKILL.md read") ?? false
            title = inProgress ? "Loading a skill" : loaded ? "Loaded a skill" : "Skill not loaded"
            detail = call.argument("name")
        case "image_generation":
            icon = "photo"
            title = tense("Making an image", "Made an image", "Image")
            detail = Self.firstLine(Self.imagePrompt(of: call))
        // Studio's own image and video models.
        case "generate_image":
            icon = "photo"
            title = tense("Making an image", "Made an image", "Image")
            detail = Self.firstLine(call.argument("prompt"))
        case "generate_video":
            icon = "film"
            title = tense("Making a video", "Made a video", "Video")
            detail = Self.firstLine(call.argument("prompt"))
        case "update_memory":
            let forgetting = Self.forgetsMemory(call)
            icon = "brain"
            title = inProgress ? (forgetting ? "Forgetting…" : "Remembering…")
                : didRun ? Self.memoryLabel(of: call, forgetting: forgetting) : "Memory"
            detail = Self.firstLine(Self.memoryFact(of: call))
        case "render_html":
            icon = "macwindow"
            title = tense("Making a canvas", "Made a canvas", "Canvas")
            detail = nil
        case "computer":
            icon = "cursorarrow.rays"
            title = tense("Using the computer", "Used the computer", "Computer use")
            // The model's reason is its own claim, so a call waiting for an
            // answer is named by its steps, as in the web app.
            let steps = call.computerSteps
            detail = (asking ? nil : call.computerWhy) ?? (steps.isEmpty ? nil : steps.joined(separator: ", "))
        default:
            if let mcp = ToolEnvelope.mcpTitle(toolName: call.name, provenance: call.provenance) {
                icon = "server.rack"
                title = mcp
            } else {
                icon = "wrench.and.screwdriver"
                title = Self.readableName(call.name)
            }
            detail = nil
        }
    }

    /// "generate_image" reads as "Generate image".
    static func readableName(_ name: String) -> String {
        let words = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        guard let first = words.first else { return "Tool" }
        return first.uppercased() + words.dropFirst()
    }

    private static func firstLine(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return line.map { String($0.trimmingCharacters(in: .whitespaces).prefix(80)) }
    }

    /// A finished image call keeps its prompt in the result: its arguments
    /// can hold Gemini's copy of the picture, too large to parse for a label.
    private static func imagePrompt(of call: ToolCall) -> String? {
        if let object = call.resultObject { return object["prompt"].string }
        return call.argument("prompt")
    }

    /// The model forgets a memory by saving `null` under its key.
    private static func forgetsMemory(_ call: ToolCall) -> Bool {
        call.argumentValues.object?["value"] == JSONValue.null
    }

    /// The saved sentence, or for a memory being forgotten, its key.
    static func memoryFact(of call: ToolCall) -> String? {
        call.argument("value") ?? call.argument("key").map(readableName)
    }

    /// How a finished memory update went, in the web app's words.
    private static func memoryLabel(of call: ToolCall, forgetting: Bool) -> String {
        let result = call.result ?? ""
        let project = call.argument("scope") == "project"
        if result.hasPrefix("Memory updated:") {
            if forgetting { return project ? "Forgotten for this project" : "Forgotten" }
            return project ? "Saved for this project" : "Saved for future chats"
        }
        if result.hasPrefix("Memory unchanged: no ") { return "No matching memory" }
        if result.hasPrefix("Memory unchanged:") { return forgetting ? "Already forgotten" : "Already remembered" }
        return forgetting ? "Couldn't forget this memory" : "Couldn't save this memory"
    }

    /// Why a memory update changed nothing, in the web app's words.
    static func memoryNote(of call: ToolCall) -> String? {
        guard let result = call.result, call.outcome != .declined,
              !result.hasPrefix("Memory updated:"), !result.hasPrefix("Memory unchanged:") else { return nil }
        if result.hasPrefix("Error: Memory is full.") {
            return "Your memory is full. Remove a saved memory to make room."
        }
        if result.hasPrefix("Error: Memory changed.") { return "Your saved memories changed. Try again." }
        if result == "Error: Memory is unavailable for this chat." { return "Memory isn't available in this chat." }
        if result == "Error: Choose personal or the current project memory." || result == "Error: Project is unavailable." {
            return "Open a chat in the relevant project to remember this there."
        }
        return "Nothing was changed. Try again."
    }

    /// Whether the saved memories are worth opening after this update, as
    /// the web app offers them: when it changed them or could have.
    static func memoryCanBeManaged(_ call: ToolCall) -> Bool {
        guard let result = call.result, call.outcome != .declined else { return false }
        return ["Memory updated:", "Memory unchanged:", "Error: Memory is full.", "Error: Memory changed."]
            .contains { result.hasPrefix($0) }
    }

    /// What the call was given, in the most readable form for its tool.
    static func input(of call: ToolCall) -> String {
        switch call.name {
        case "python": return call.argument("code") ?? call.formattedArguments
        case "terminal": return call.argument("command") ?? call.formattedArguments
        // Their arguments can hold Gemini's own copy of the code or picture.
        // A file operation's header names the file; its command is a verb.
        case "code_execution":
            return call.argument("kind") == "text_editor" ? "" : call.argument("code") ?? call.argument("command") ?? ""
        case "image_generation": return imagePrompt(of: call) ?? ""
        case "generate_image", "generate_video": return call.argument("prompt") ?? call.formattedArguments
        // The card names the skill; the arguments are the server's bookkeeping.
        case "studio_load_skill": return ""
        case "web_search", "web_fetch":
            return call.argument("url") ?? call.argument("query") ?? call.imageQueryLabel ?? call.formattedArguments
        case "search_knowledge_base": return call.argument("query") ?? call.formattedArguments
        case "deep_research": return call.argument("question") ?? call.formattedArguments
        case "update_memory": return memoryFact(of: call) ?? call.formattedArguments
        case "render_html": return call.argument("code") ?? call.formattedArguments
        case "computer":
            let steps = call.computerSteps
            guard !steps.isEmpty else { return call.computerCallAsSent }
            return steps.joined(separator: "\n") + (call.computerStepsSayAll ? "" : "\n\n" + call.computerCallAsSent)
        default: return call.formattedArguments
        }
    }

    /// The input with the call as sent under it, where `input` leaves it out.
    static func fullInput(of call: ToolCall) -> String {
        let input = input(of: call)
        guard call.name == "computer", !call.computerSteps.isEmpty, call.computerStepsSayAll else { return input }
        return input + "\n\n" + call.computerCallAsSent
    }

    /// How a code tool's input is shown and shared, with the web app's file
    /// names (script.py, command.sh); nil for other tools.
    static func codeCell(of call: ToolCall) -> (language: String, fileName: String)? {
        switch call.name {
        case "python" where call.argument("code") != nil: return ("python", "script.py")
        case "terminal" where call.argument("command") != nil: return ("bash", "command.sh")
        case "code_execution" where call.argument("kind") != "text_editor":
            // Gemini's sandbox runs only Python, whatever language it names.
            if call.argument("code") != nil { return ("python", "script.py") }
            return call.argument("command") == nil ? nil : ("bash", "command.sh")
        default: return nil
        }
    }

    static func inputTitle(of call: ToolCall) -> String {
        switch call.name {
        case "python": return "Code"
        case "terminal": return "Command"
        case "render_html": return call.argument("code") != nil ? "HTML" : "Input"
        case "computer": return call.computerSteps.isEmpty ? "Input" : "Steps"
        case "web_search", "web_fetch": return call.argument("url") != nil ? "Page" : "Search"
        case "search_knowledge_base": return "Search"
        case "deep_research": return call.argument("question") != nil ? "Question" : "Input"
        default: return "Input"
        }
    }

    /// Input that is prose rather than code, read in the body font.
    static func inputIsProse(_ call: ToolCall) -> Bool {
        (call.name == "deep_research" && call.argument("question") != nil)
            || (call.name == "update_memory" && memoryFact(of: call) != nil)
    }

    /// What the user is asked to allow.
    static func approvalPrompt(for call: ToolCall) -> String {
        switch call.name {
        case "web_search", "web_fetch":
            if let url = call.argument("url") { return "Open \(URL(string: url)?.host() ?? url)?" }
            return "Search the web?"
        case "python": return "Run this Python code?"
        case "terminal": return "Run this command?"
        case "edit_file": return call.argument("path").map { "Change \($0)?" } ?? "Change a file?"
        case "view_image": return call.argument("path").map { "Look at \($0)?" } ?? "Look at an image?"
        case "search_knowledge_base": return "Search your documents?"
        case "deep_research": return "Start deep research on this question?"
        case "update_memory": return forgetsMemory(call) ? "Forget this memory?" : "Save this to memory?"
        case "studio_load_skill": return call.argument("name").map { "Load the skill @\($0)?" } ?? "Load a skill?"
        case "render_html": return "Show this canvas?"
        case "computer": return "Use the computer?"
        default:
            if let mcp = ToolEnvelope.mcpTitle(toolName: call.name, provenance: call.provenance) { return "Use \(mcp)?" }
            return "Use \(readableName(call.name).lowercased())?"
        }
    }
}

// MARK: - Approval

/// Allow, Always allow and Deny for a call the server holds, with what it
/// would run and what it could reach.
private struct ToolApprovalCard: View {
    @Environment(AppModel.self) private var app
    let call: ToolCall

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ToolSummary.approvalPrompt(for: call))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.foreground)
            if let disclosure = call.imageDisclosure {
                Text(disclosure)
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
            } else if call.name == "computer" {
                Text(call.computerUseNote ?? ToolCall.computerUseDefaultNote)
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
            } else if let note = call.sandboxNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
            }
            let input = ToolSummary.input(of: call)
            if !input.isEmpty {
                ApprovalPreview(text: input, full: ToolSummary.fullInput(of: call), prose: ToolSummary.inputIsProse(call))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
            .buttonStyle(.plain)
            // An archived chat is only read until it is restored.
            .disabled(app.chat.openChatIsArchived)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var buttons: some View {
        Button {
            app.chat.decide(call, allow: true)
            Haptics.tap()
        } label: {
            capsule(call.imageDisclosure == nil ? "Allow" : "Share once", primary: true)
        }
        // The server decides when a computer-use call asks, so only the one
        // app it asks about can be always allowed, and not while the chat asks
        // about everything, as in the web app.
        if call.imageDisclosure == nil, call.name == "computer", let name = call.computerUseApp,
           app.chat.openChatPermissionMode != .ask {
            Button {
                app.chat.decide(call, allow: true, always: true)
                Haptics.tap()
            } label: {
                capsule("Always allow \(name)", primary: false)
            }
            .accessibilityHint("Lets models use this app without asking, in every chat")
        }
        if call.imageDisclosure == nil, call.name != "computer" {
            Button {
                app.chat.decide(call, allow: true, always: true)
                Haptics.tap()
            } label: {
                capsule("Always allow", primary: false)
            }
            .accessibilityHint("Allows this tool for the rest of this chat without asking")
        }
        Button {
            app.chat.decide(call, allow: false)
            Haptics.tap()
        } label: {
            capsule("Deny", primary: false)
        }
    }

    private func capsule(_ title: String, primary: Bool) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .foregroundStyle(primary ? Theme.primaryForeground : Theme.foreground)
            .background(primary ? Theme.primary : Theme.secondary, in: Capsule())
    }
}

/// What an approval would run, cut to a few lines until asked for all of it.
private struct ApprovalPreview: View {
    let text: String
    /// What "Show all" shows, when it is more than `text`.
    var full: String?
    /// A question or other plain sentences, not code.
    var prose = false
    @State private var showAll = false

    private static let lineLimit = 8
    private static let charLimit = 20_000

    private var isLong: Bool {
        text.utf16.count > 600 || text.split(separator: "\n", omittingEmptySubsequences: false).count > Self.lineLimit
            || (full.map { $0 != text } ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(showAll ? String((full ?? text).prefix(Self.charLimit)) : text)
                .font(prose ? .footnote : .caption.monospaced())
                .foregroundStyle(Theme.foreground)
                .lineLimit(showAll ? nil : Self.lineLimit)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if isLong {
                Button(showAll ? "Show less" : "Show all") {
                    withAnimation(.snappy(duration: 0.2)) { showAll.toggle() }
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.link)
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Input and output

/// Monospaced text in a box that scrolls once it is tall. Long text is cut
/// until "Show more"; live output shows its latest part.
struct ToolTextBox: View {
    let title: String
    let text: String
    /// Output still arriving: the end is the part worth seeing.
    var followsTail = false
    /// Offers Copy, which takes the whole text however much is shown.
    var copyable = false

    @State private var showAll = false
    @State private var copied = false

    private static let previewLimit = 3_000
    private static let fullLimit = 100_000

    var body: some View {
        let length = text.utf16.count
        let limit = showAll ? Self.fullLimit : Self.previewLimit
        let shown = length <= limit ? text : String(followsTail ? text.suffix(limit) : text.prefix(limit))
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.mutedForeground)
                if copyable {
                    Spacer()
                    copyButton
                }
            }
            // As tall as its text, up to a limit; longer text scrolls.
            ScrollView { monospaced(shown) }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(followsTail ? .bottom : .top)
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
            if length > limit, !followsTail {
                if showAll {
                    Text("Showing the first \(Self.fullLimit.formatted()) characters.")
                        .font(.footnote)
                        .foregroundStyle(Theme.mutedForeground)
                } else {
                    Button("Show more") { showAll = true }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.link)
                        .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
            Haptics.tap()
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                copied = false
            }
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption.weight(.medium))
                .labelStyle(.titleAndIcon)
                .contentTransition(.symbolEffect(.replace))
                .frame(minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.mutedForeground)
        .padding(.vertical, -6)
        .accessibilityLabel(copied ? "Copied" : "Copy \(title.lowercased())")
    }

    private func monospaced(_ value: String) -> some View {
        Text(value)
            .font(.caption.monospaced())
            .foregroundStyle(Theme.foreground)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A web address in the same box, opened as other links in the chat are.
private struct ToolLinkBox: View {
    let title: String
    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.mutedForeground)
            Link(destination: url) {
                Text(url.absoluteString)
                    .font(.caption.monospaced())
                    .lineLimit(4)
                    .truncationMode(.middle)
                    .foregroundStyle(Theme.link)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contextMenu {
                Button("Copy link", systemImage: "doc.on.doc") { UIPasteboard.general.url = url }
                ShareLink(item: url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Images

/// Images a call produced, side by side; tapping one opens it full screen.
private struct ToolImagesView: View {
    let images: [ToolImage]
    let callID: String
    var imageEdit: ImageEditReference?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images) { image in
                    ToolImageThumbnail(image: image, callID: callID, large: images.count == 1, imageEdit: imageEdit)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

private struct ToolImageThumbnail: View {
    @Environment(AppModel.self) private var app
    @Environment(\.replyPictureGallery) private var gallery
    let image: ToolImage
    let callID: String
    let large: Bool
    let imageEdit: ImageEditReference?

    @State private var loaded: UIImage?
    @State private var failed = false
    @State private var attempt = 0
    @State private var viewing = false

    private var size: CGSize { large ? CGSize(width: 280, height: 210) : CGSize(width: 160, height: 120) }

    var body: some View {
        Button {
            if loaded != nil {
                if let gallery { gallery(picture) } else { viewing = true }
            } else if failed {
                failed = false
                attempt += 1
            }
        } label: {
            ZStack {
                Theme.secondary
                if let loaded {
                    Image(uiImage: loaded)
                        .resizable()
                        .scaledToFill()
                } else if failed {
                    VStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                        Text("Tap to retry").font(.caption2)
                    }
                    .foregroundStyle(Theme.mutedForeground)
                } else {
                    ProgressView()
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(failed ? "Image \(image.name) didn't load. Tap to retry." : "Image \(image.name)")
        .task(id: "\(image.id)#\(attempt)") { await load() }
        .fullScreenCover(isPresented: $viewing) {
            if let loaded {
                ToolImageViewer(image: loaded, name: image.name)
            }
        }
        .presentsOverChat(viewing)
        .inReplyGallery(loaded == nil ? nil : picture)
    }

    private var picture: ReplyPicture {
        ReplyPicture(source: .tool(image, cacheKey: callID), name: image.name, imageEdit: imageEdit)
    }

    private func load() async {
        if loaded != nil { return }
        if let cached = ToolImageLoader.cached(image, call: callID) {
            loaded = cached
            return
        }
        do {
            let fetched = try await ToolImageLoader.load(image, call: callID, api: app.chat.api)
            guard !Task.isCancelled else { return }
            loaded = fetched
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            failed = true
        }
    }
}

/// Fetches and keeps tool images. Sandbox files need the session's
/// credentials, so they cannot be loaded by URL.
enum ToolImageLoader {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private struct Unreadable: Error {}

    /// Kept per call: a later call can write a new picture to the same file.
    private static func key(_ image: ToolImage, call: String) -> NSString {
        "\(call)|\(image.id)" as NSString
    }

    static func cached(_ image: ToolImage, call: String) -> UIImage? {
        cache.object(forKey: key(image, call: call))
    }

    static func load(_ image: ToolImage, call: String, api: APIClient) async throws -> UIImage {
        let data: Data
        switch image {
        case .sandbox(let session, let file):
            let route = ToolEnvelope.sandboxRoute(session: session, file: file)
            data = try await api.data(route.path, query: route.query)
        case .inline(let encoded, _):
            guard let decoded = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else { throw Unreadable() }
            data = decoded
        }
        guard let decoded = UIImage(data: data) else { throw Unreadable() }
        let prepared = await decoded.byPreparingForDisplay() ?? decoded
        cache.setObject(prepared, forKey: key(image, call: call), cost: data.count)
        return prepared
    }

    static func clear() {
        cache.removeAllObjects()
    }
}

/// A tool's image on its own: pinch or double-tap to zoom, and share.
struct ToolImageViewer: View {
    let image: UIImage
    let name: String
    /// The page a search picture came from.
    var sourcePage: URL?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ZoomableImage(image: image)
                .ignoresSafeArea(edges: .bottom)
                .background(Theme.background)
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview(name, image: Image(uiImage: image))
                        ) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Share")
                    }
                    if let sourcePage {
                        ToolbarItem(placement: .bottomBar) {
                            Button("Open source page", systemImage: "safari") { openURL(sourcePage) }
                                .labelStyle(.titleAndIcon)
                        }
                    }
                }
        }
    }
}

/// UIKit's zooming scroll view, which pans and zooms an image the way
/// Photos does.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 6
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
        ])
        context.coordinator.imageView = imageView
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func toggleZoom(_ gesture: UITapGestureRecognizer) {
            guard let scrollView = gesture.view as? UIScrollView else { return }
            if scrollView.zoomScale > 1 {
                scrollView.setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let size = CGSize(width: scrollView.bounds.width / 2.5, height: scrollView.bounds.height / 2.5)
                scrollView.zoom(to: CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), size: size), animated: true)
            }
        }
    }
}

// MARK: - Full Studio

/// Opens Full Studio at the chat with this id, or at its home page for
/// `nil`; set by the chat screen.
/// Always equal, so the new closure each chat-screen update makes (one per
/// streamed token) does not redraw every tool card in the transcript.
struct OpenChatInStudioAction: Equatable {
    let handler: (String?) -> Void

    func callAsFunction(_ threadID: String?) { handler(threadID) }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct OpenChatInStudioKey: EnvironmentKey {
    static let defaultValue: OpenChatInStudioAction? = nil
}

extension EnvironmentValues {
    var openChatInStudio: OpenChatInStudioAction? {
        get { self[OpenChatInStudioKey.self] }
        set { self[OpenChatInStudioKey.self] = newValue }
    }
}
