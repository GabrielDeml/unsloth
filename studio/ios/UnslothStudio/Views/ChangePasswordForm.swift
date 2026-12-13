// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The server's rules for a new password (`/api/auth/change-password`), checked
/// before sending so mistakes show while typing.
enum PasswordRules {
    static let minimumLength = 8

    /// What is wrong with the new password so far, or nil. Says nothing until
    /// a new password is typed.
    static func problem(current: String, new: String, confirm: String) -> String? {
        if new.isEmpty { return nil }
        if new.count < minimumLength { return "Use at least \(minimumLength) characters." }
        if new.contains(where: \.isWhitespace) { return "Passwords can't contain spaces." }
        if !confirm.isEmpty, new != confirm { return "The two passwords don't match." }
        if !current.isEmpty, new == current { return "Choose a password different from the current one." }
        return nil
    }

    static func isComplete(current: String, new: String, confirm: String) -> Bool {
        !current.isEmpty && new.count >= minimumLength && new == confirm
            && problem(current: current, new: new, confirm: confirm) == nil
    }
}

/// Settings › Change password: the same change as the one a new server asks
/// for, made at any time. This device stays signed in.
struct ChangePasswordForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var current = ""
    @State private var new = ""
    @State private var confirm = ""
    @State private var isSaving = false
    @State private var failure: String?
    @State private var changed = false
    @FocusState private var field: Field?

    private enum Field { case current, new, confirm }

    private var canSave: Bool {
        !isSaving && PasswordRules.isComplete(current: current, new: new, confirm: confirm)
    }

    var body: some View {
        Form {
            Section {
                SecureField("Current password", text: $current)
                    .textContentType(.password)
                    .focused($field, equals: .current)
                    .submitLabel(.next)
                    .onSubmit { field = .new }
                SecureField("New password", text: $new)
                    .textContentType(.newPassword)
                    .focused($field, equals: .new)
                    .submitLabel(.next)
                    .onSubmit { field = .confirm }
                SecureField("Confirm new password", text: $confirm)
                    .textContentType(.newPassword)
                    .focused($field, equals: .confirm)
                    .submitLabel(.done)
                    .onSubmit(save)
            } footer: {
                Text("At least \(PasswordRules.minimumLength) characters, without spaces. Other devices and browsers signed in to this account are signed out and need the new password.")
            }
            .disabled(isSaving)

            if let message = failure ?? PasswordRules.problem(current: current, new: new, confirm: confirm) {
                Section {
                    Label {
                        Text(message)
                            .font(.subheadline)
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(Theme.destructive)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .navigationTitle("Change password")
        .navigationBarTitleDisplayMode(.inline)
        // The new session lands when the request ends; leaving first could
        // sign this device back in after a sign-out.
        .navigationBarBackButtonHidden(isSaving)
        .interactiveDismissDisabled(isSaving)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save", action: save)
                        .disabled(!canSave)
                }
            }
        }
        .onChange(of: current) { _, _ in failure = nil }
        .onChange(of: new) { _, _ in failure = nil }
        .onAppear { field = .current }
        .alert("Password changed", isPresented: $changed) {
            Button("OK") { dismiss() }
        } message: {
            Text("Use the new password the next time you sign in.")
        }
    }

    private func save() {
        guard canSave else { return }
        field = nil
        failure = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await app.changePasswordFromSettings(current: current, new: new)
                current = ""
                new = ""
                confirm = ""
                Haptics.success()
                changed = true
            } catch is CancellationError {
                // The server was changed while this one was answering.
            } catch {
                failure = AppModel.describe(error)
            }
        }
    }
}
