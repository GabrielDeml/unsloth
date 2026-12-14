// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The composer's draft in a full-height editor, for a message longer than
/// the field shows. Edits the composer's own text and attachments, so
/// Done just goes back to the field.
struct ComposerEditorSheet: View {
    @Binding var text: String
    let attachments: ComposerAttachments

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 4) {
                if !attachments.isEmpty || attachments.imageImports > 0 {
                    ComposerAttachmentStrip(attachments: attachments)
                        .padding(.horizontal, 16)
                }
                TextEditor(text: $text)
                    .font(.body)
                    .foregroundStyle(Theme.foreground)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .padding(.horizontal, 11)
            }
            .background(Theme.background)
            .navigationTitle("Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { focused = true }
        }
    }
}
