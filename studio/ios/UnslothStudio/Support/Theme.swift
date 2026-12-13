// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import UIKit

/// Colors lifted from the Studio web theme (`studio/frontend/src/index.css`,
/// `:root` and `.dark`), so the phone app reads as the same product.
enum Theme {
    /// Unsloth green (`--primary`).
    static let primary = Color(hex: 0x17B88B)
    static let primaryForeground = Color.white

    static let background = Color(light: 0xFEFEFD, dark: 0x181818)
    static let foreground = Color(light: 0x0F1114, dark: 0xFCFCFC)
    static let card = Color(light: 0xFFFFFF, dark: 0x272727)
    static let sidebar = Color(light: 0xFFFFFF, dark: 0x272727)
    static let secondary = Color(light: 0xF2F2F2, dark: 0x303030)
    static let accent = Color(light: 0xECECEC, dark: 0x3A3A3A)
    static let border = Color(light: 0xE5E5E5, dark: 0x3A3A3A)
    static let mutedForeground = Color(light: 0x737373, dark: 0xB0B0B0)
    static let iconForeground = Color(light: 0x555555, dark: 0xC4C4C4)
    static let destructive = Color(light: 0xCE4035, dark: 0xE5584C)
    static let link = Color(light: 0x0E8F6B, dark: 0x3FD3A8)

    /// The user's message bubble (`--secondary`).
    static let userBubble = secondary
    static let composer = Color(light: 0xFFFFFF, dark: 0x272727)

    static let codeBackground = Color(light: 0xF7F7F6, dark: 0x1F1F1F)
    static let codeHeaderBackground = Color(light: 0xEFEFEE, dark: 0x2A2A2A)
    static let inlineCodeBackground = Color(light: 0xEDEDEC, dark: 0x333333)

    static let syntaxComment = Color(light: 0x8A8F98, dark: 0x7D8590)
    static let syntaxString = Color(light: 0x0E7C5E, dark: 0x6FD9B5)
    static let syntaxNumber = Color(light: 0xB25E09, dark: 0xF0A45D)
    static let syntaxKeyword = Color(light: 0xA626A4, dark: 0xD79BF2)
    static let syntaxFunction = Color(light: 0x2A62C9, dark: 0x82AAFF)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }

    /// A color that follows the system light/dark appearance.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// The appearance chosen in Settings: follow the system, or force light or dark.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    private var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Applies the choice to every window, so open sheets and the embedded web
    /// app switch together with the screen behind them.
    @MainActor
    func apply() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = interfaceStyle
            }
        }
    }
}
