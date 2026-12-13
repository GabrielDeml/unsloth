// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// A Python or terminal call that moved to the background on the server:
/// whether it still runs, for how long, its latest output, and Stop. It
/// asks the server again every few seconds while the task runs, the card is
/// on screen and the app is in front.
struct BackgroundTaskPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    let threadID: String
    let label: String
    /// What the call printed before it moved, shown until the server answers.
    let handoffOutput: String
    /// The card is open. A task that has ended keeps to one line until
    /// then, like any finished call; a running one shows its output.
    let expanded: Bool
    @Binding var lookup: BackgroundTaskLookup

    @State private var onScreen = true
    @State private var refreshes = 0
    @State private var confirmingStop = false
    @State private var stopping = false

    private static let pollInterval: Duration = .seconds(2)
    private static let retryInterval: Duration = .seconds(6)

    private var task: BackgroundTask? {
        if case .ready(let task) = lookup { return task }
        return nil
    }

    private var runningTask: BackgroundTask? {
        task.flatMap { $0.state == .running ? $0 : nil }
    }

    private var output: String {
        guard let task, !task.tail.isEmpty else { return handoffOutput }
        return task.tail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Label {
                    Text(lookup.summary)
                } icon: {
                    Image(systemName: lookup.isRunning ? "clock.arrow.circlepath" : "clock")
                        .accessibilityHidden(true)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.mutedForeground)
                .accessibilityAddTraits(.updatesFrequently)
                Spacer(minLength: 0)
                if let runningTask {
                    stopButton(runningTask)
                }
            }
            if expanded || runningTask != nil {
                if lookup == .gone {
                    note("Its record is gone: Unsloth restarted, or the task ended long ago. This is the output from when it moved to the background.")
                }
                if let task, !task.note.isEmpty {
                    note(task.note)
                }
                if let task, task.outputLines > BackgroundTask.tailLines {
                    note("Last \(BackgroundTask.tailLines) of \(task.outputLines.formatted()) lines")
                }
                if !output.isEmpty {
                    ToolTextBox(title: "Output", text: output, followsTail: true)
                }
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            guard let visible = proxy.bounds(of: .scrollView) else { return true }
            return visible.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { visible in
            onScreen = visible
        }
        .task(id: "\(threadID)/\(label)#\(scenePhase == .active && onScreen)#\(refreshes)") {
            guard scenePhase == .active, onScreen else { return }
            await poll()
        }
        .alert("Stop this background task?", isPresented: $confirmingStop, presenting: runningTask) { task in
            Button("Stop task", role: .destructive) {
                Task { await stop(task) }
            }
            Button("Keep running", role: .cancel) {}
        } message: { task in
            Text(stopMessage(task))
        }
    }

    private func stopButton(_ task: BackgroundTask) -> some View {
        Button {
            confirmingStop = true
        } label: {
            Group {
                if stopping {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("Stop")
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.destructive)
            .padding(.horizontal, 14)
            .frame(minHeight: 30)
            .background(Theme.secondary, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(stopping)
        .accessibilityLabel(stopping ? "Stopping the background task" : "Stop background task")
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.mutedForeground)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func stopMessage(_ task: BackgroundTask) -> String {
        let firstLine = task.command.split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) } ?? ""
        let what = firstLine.isEmpty ? "This task" : "\u{201C}\(firstLine)\u{201D}"
        return "\(what) has been running for \(BackgroundTask.longDuration(task.elapsedSeconds)). "
            + "Stopping it ends the process and anything it started. The output so far is kept."
    }

    /// Asks until the task is no longer running. A failed look is tried
    /// again a little later, keeping what is shown.
    private func poll() async {
        while !Task.isCancelled, lookup.isRunning {
            let next = await app.chat.backgroundTask(threadID: threadID, label: label)
            guard !Task.isCancelled else { return }
            if let next, next != lookup { lookup = next }
            guard lookup.isRunning else { return }
            try? await Task.sleep(for: next == nil ? Self.retryInterval : Self.pollInterval)
        }
    }

    private func stop(_ task: BackgroundTask) async {
        stopping = true
        defer { stopping = false }
        do {
            try await app.chat.stopBackgroundTask(id: task.id)
            Haptics.tap()
        } catch {
            _ = app.chat.report(error, prefix: "Couldn't stop the background task. ")
        }
        refreshes += 1
    }
}
