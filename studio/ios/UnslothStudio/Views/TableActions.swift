// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// What the web app offers on every table in a reply: copy it as Markdown
/// or CSV, save it as a CSV file (here through the share sheet), and view
/// it full screen.
@MainActor
struct TableActions {
    let header: [String]
    let rows: [[String]]
    /// Nil where the table is already full screen.
    var showFullScreen: (() -> Void)?

    /// Worked out on a tap, so a long table costs nothing until then.
    private var export: TableExport { TableExport(markdownHeader: header, rows: rows) }

    func copyMarkdown() { Self.copy(export.markdown) }
    func copyCSV() { Self.copy(export.csv) }
    func shareCSV() { TableShare.present(csv: export.csv) }

    static func copy(_ text: String) {
        UIPasteboard.general.string = text
        Haptics.success()
    }
}

/// The table actions as menu items, for a cell's long-press menu, the
/// button under a table and the full-screen view.
struct TableActionButtons: View {
    let actions: TableActions

    var body: some View {
        Button("Copy as Markdown", systemImage: "doc.plaintext") { actions.copyMarkdown() }
        Button("Copy as CSV", systemImage: "tablecells") { actions.copyCSV() }
        Button("Share as CSV", systemImage: "square.and.arrow.up") { actions.shareCSV() }
        if let showFullScreen = actions.showFullScreen {
            Button("View full screen", systemImage: "arrow.up.left.and.arrow.down.right", action: showFullScreen)
        }
    }
}

/// A table on its own, scrolling both ways at its natural column widths,
/// with selectable text.
struct TableFullScreenSheet: View {
    let header: [String]
    let rows: [[String]]

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView([.horizontal, .vertical]) {
                    TableGrid(header: header, rows: rows)
                        .padding(16)
                        // A two-way scroll view centres content smaller
                        // than itself; a small table belongs at the top.
                        .frame(
                            minWidth: geometry.size.width,
                            minHeight: geometry.size.height,
                            alignment: .topLeading
                        )
                }
            }
            .background(Theme.background)
            .navigationTitle("Table")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        TableActionButtons(actions: TableActions(header: header, rows: rows))
                    } label: {
                        Label("Table options", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
    }
}

/// Shares a table as `table.csv`, the web app's download name, or a code
/// block as its file. The file lives in a folder of its own under the
/// temporary directory and is removed once the share sheet closes.
@MainActor
enum TableShare {
    private static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("TableExports", isDirectory: true)
    private static var clearedLeftovers = false

    static func present(csv: String) {
        present(csv, named: "table.csv")
    }

    static func present(_ text: String, named name: String) {
        // Files a previous run left when the app was closed mid-share.
        if !clearedLeftovers {
            clearedLeftovers = true
            try? FileManager.default.removeItem(at: folder)
        }
        let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            return
        }
        // Waits for the menu that asked to finish closing.
        Task { @MainActor in
            guard let presenter = topViewController() else {
                try? FileManager.default.removeItem(at: directory)
                return
            }
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.completionWithItemsHandler = { _, _, _, _ in
                try? FileManager.default.removeItem(at: directory)
            }
            // iPad shows the sheet as a popover, which needs an anchor.
            sheet.popoverPresentationController?.sourceView = presenter.view
            sheet.popoverPresentationController?.sourceRect = CGRect(
                x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0
            )
            sheet.popoverPresentationController?.permittedArrowDirections = []
            presenter.present(sheet, animated: true)
        }
    }

    /// The front-most screen of the window in use, so the share sheet also
    /// opens over the full-screen table.
    private static func topViewController() -> UIViewController? {
        // The window that was just tapped is the key one; with two of the
        // app's windows side by side on iPad, both scenes are active.
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        guard var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
