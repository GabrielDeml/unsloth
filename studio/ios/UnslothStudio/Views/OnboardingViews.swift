// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Network
import SwiftUI

// MARK: - Shared chrome

/// Centered column used by the connect / sign-in screens, mirroring the web
/// login page: mascot, title, muted subtitle, then the form.
private struct GateLayout<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Image("Mascot")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 96, height: 96)
                    .padding(.bottom, 18)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.foreground)
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Theme.mutedForeground)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
                    .padding(.bottom, 26)
                content
            }
            .frame(maxWidth: 380)
            .padding(.horizontal, 24)
            .padding(.top, 56)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
    }
}

private struct FieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.body)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
    }
}

extension View {
    func gateField() -> some View { modifier(FieldStyle()) }
}

struct PrimaryButton: View {
    let title: String
    var isBusy = false
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title)
                    .font(.body.weight(.semibold))
                    .opacity(isBusy ? 0 : 1)
                if isBusy { ProgressView().tint(.white) }
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(Theme.primaryForeground)
            .background(Theme.primary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || isBusy)
    }
}

private struct ErrorText: View {
    let message: String?

    var body: some View {
        if let message, !message.isEmpty {
            Label(message, systemImage: "exclamationmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(Theme.destructive)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Server

struct ServerSetupView: View {
    @Environment(AppModel.self) private var app

    @State private var address = ""
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var showServiceToken = false
    /// The server the prefilled service token was saved for.
    @State private var savedTokenOrigin: String?
    @FocusState private var addressFocused: Bool

    var body: some View {
        GateLayout(
            title: "Connect to Unsloth Studio",
            subtitle: "Enter the address of the Studio server you run."
        ) {
            VStack(spacing: 14) {
                TextField(
                    "Server address",
                    text: $address,
                    prompt: Text("https://studio.example.com").foregroundStyle(Theme.mutedForeground.opacity(0.7))
                )
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit(connect)
                    .gateField()
                    .accessibilityLabel("Server address")

                DisclosureGroup(isExpanded: $showServiceToken) {
                    VStack(spacing: 10) {
                        TextField("Client ID", text: $clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .gateField()
                        SecureField("Client secret", text: $clientSecret)
                            .gateField()
                        Text("Only needed if your tunnel is behind Cloudflare Access and you use a service token. Leave blank to sign in to Access with your email instead.")
                            .font(.caption)
                            .foregroundStyle(Theme.mutedForeground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.top, 10)
                } label: {
                    Text("Cloudflare Access service token")
                        .font(.footnote)
                        .foregroundStyle(Theme.mutedForeground)
                }
                .tint(Theme.mutedForeground)

                ErrorText(message: app.errorMessage)

                PrimaryButton(
                    title: "Connect",
                    isBusy: app.isBusy,
                    isEnabled: !address.trimmingCharacters(in: .whitespaces).isEmpty,
                    action: connect
                )
                .padding(.top, 4)
            }
        }
        .onAppear {
            if address.isEmpty { address = app.suggestedAddress }
            clientID = app.accessClientID
            clientSecret = app.accessClientSecret
            showServiceToken = !clientID.isEmpty
            savedTokenOrigin = clientID.isEmpty ? nil : app.serverURL?.canonicalOrigin
        }
    }

    private func connect() {
        addressFocused = false
        // A service token saved for one server is not sent along to another:
        // for a different address the prefilled one is dropped and has to be
        // typed again.
        if let savedTokenOrigin, let origin = AppModel.normalize(address)?.canonicalOrigin,
           origin != savedTokenOrigin,
           clientID == app.accessClientID, clientSecret == app.accessClientSecret {
            clientID = ""
            clientSecret = ""
            self.savedTokenOrigin = nil
        }
        Task { await app.connect(address: address, clientID: clientID, clientSecret: clientSecret) }
    }
}

// MARK: - Server out of reach

/// The saved server did not answer at launch. It stays saved, and is tried
/// again when the app comes back to the front or the network changes.
struct ServerUnreachableView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        GateLayout(
            title: "Can't reach \(app.serverHost)",
            subtitle: "Check that this device is online and that the Studio server is running."
        ) {
            VStack(spacing: 14) {
                ErrorText(message: app.errorMessage)

                PrimaryButton(title: "Try again", isBusy: app.isBusy) {
                    Task { await app.retryConnection() }
                }
                .padding(.top, 4)

                Button("Use a different server") {
                    Task { await app.changeServer() }
                }
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
                .padding(.top, 10)
            }
        }
        .task {
            // The first path is the network as it was when the try failed.
            var sawFirst = false
            for await path in NWPathMonitor() {
                if sawFirst, path.status == .satisfied { await app.retryConnection() }
                sawFirst = true
            }
        }
    }
}

// MARK: - Sign in

struct LoginView: View {
    @Environment(AppModel.self) private var app

    @State private var username = ""
    @State private var password = ""
    @FocusState private var focus: Field?

    private enum Field { case username, password }

    var body: some View {
        GateLayout(title: "Welcome back", subtitle: "Sign in to \(app.serverHost)") {
            VStack(spacing: 14) {
                if app.loginMode == "multi" {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focus, equals: .username)
                        .onSubmit { focus = .password }
                        .gateField()
                }
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focus, equals: .password)
                    .onSubmit(signIn)
                    .gateField()

                ErrorText(message: app.errorMessage)

                PrimaryButton(
                    title: "Sign in",
                    isBusy: app.isBusy,
                    isEnabled: !password.isEmpty,
                    action: signIn
                )
                .padding(.top, 4)

                Button("Use a different server") {
                    Task { await app.changeServer() }
                }
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
                .padding(.top, 10)
            }
        }
    }

    private func signIn() {
        focus = nil
        Task {
            await app.signIn(username: username, password: password)
            if app.phase != .login { password = "" }
        }
    }
}

// MARK: - Forced password change

struct ChangePasswordView: View {
    @Environment(AppModel.self) private var app

    @State private var current = ""
    @State private var new = ""
    @State private var confirm = ""

    private var problem: String? {
        PasswordRules.problem(current: current, new: new, confirm: confirm)
    }

    var body: some View {
        GateLayout(
            title: "Set a new password",
            subtitle: "This server asks you to replace its setup password before you continue."
        ) {
            VStack(spacing: 14) {
                SecureField("Current password", text: $current)
                    .textContentType(.password)
                    .gateField()
                SecureField("New password", text: $new)
                    .textContentType(.newPassword)
                    .gateField()
                SecureField("Confirm new password", text: $confirm)
                    .textContentType(.newPassword)
                    .gateField()

                ErrorText(message: problem ?? app.errorMessage)

                PrimaryButton(
                    title: "Save and continue",
                    isBusy: app.isBusy,
                    isEnabled: PasswordRules.isComplete(current: current, new: new, confirm: confirm)
                ) {
                    Task { await app.changePassword(current: current, new: new) }
                }
                .padding(.top, 4)

                Button("Sign out") {
                    Task { await app.signOut() }
                }
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
                .padding(.top, 10)
            }
        }
    }
}
