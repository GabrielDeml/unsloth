// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// A message's text in a plain text view, where any range can be selected
/// and copied. SwiftUI's text selection copies only whole blocks on iPhone.
struct SelectTextSheet: View {
    let text: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableText(text: text)
                .background(Theme.background.ignoresSafeArea())
                .navigationTitle("Select text")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

private struct SelectableText: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = UIColor(Theme.foreground)
        view.tintColor = UIColor(Theme.primary)
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 24, right: 12)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}

/// Corrects a finished reply's text, as the web app's "Edit response":
/// thinking sits in `<THINK>` tags and each card is a `<TOOL n: name>`
/// marker that keeps it in place.
struct EditReplySheet: View {
    let message: ChatMessage

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var edit: ReplyEdit?
    @State private var text = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                if edit != nil {
                    TextEditor(text: $text)
                        .font(.body)
                        .foregroundStyle(Theme.foreground)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 12)
                } else if error == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Edit response")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(edit == nil || saving || app.chat.replyEditIsBlocked(message))
                }
            }
        }
        .interactiveDismissDisabled(edit.map { $0.text != text } ?? false)
        .task {
            do {
                let loaded = try await app.chat.replyEdit(for: message)
                text = loaded.text
                edit = loaded
            } catch is CancellationError {
            } catch {
                self.error = "Couldn't load the reply. \(error.localizedDescription)"
            }
        }
    }

    private func save() {
        guard let edit else { return }
        saving = true
        error = nil
        Task {
            do {
                try await app.chat.saveReplyEdit(edit, text: text, of: message)
                dismiss()
            } catch {
                self.error = "Couldn't save the edit. \(error.localizedDescription)"
            }
            saving = false
        }
    }
}
