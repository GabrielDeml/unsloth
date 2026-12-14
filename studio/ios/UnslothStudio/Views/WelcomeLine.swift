// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI

/// The empty chat's greeting, picked as the web app picks it (`buildWelcome`
/// in thread.tsx): by the hour, with the account's name on some lines. The
/// pick is made once, so the line does not change while it is shown. A
/// custom greeting set in the web app shows instead.
struct WelcomeLine: View {
    var name: String?
    var custom: String?

    @State private var hour = Calendar.current.component(.hour, from: .now)
    @State private var rolls = (Double.random(in: 0..<1), Double.random(in: 0..<1))

    var body: some View {
        Text(custom ?? Self.line(hour: hour, name: name, rolls: rolls))
            .multilineTextAlignment(.center)
    }

    static func line(hour: Int, name: String?, rolls: (Double, Double)) -> String {
        func named(_ line: String) -> String { name.map { "\(line), \($0)" } ?? line }
        let base = [named("Good to see you"), "Ready when you are", "What’s on your mind today?", "How can I help?"]
        let lines: [String]
        switch hour {
        case 4..<9:
            lines = base + [named("Good morning")]
        case 17..<23:
            lines = rolls.1 < 0.75 ? [named("Good evening"), "What’s on for tonight?"] : base
        case 23..., ..<4:
            lines = ["Night owl mode?", "Late night ideas?", "Up late with an idea?", named("The night shift begins")]
        default:
            lines = base
        }
        return lines[min(Int(rolls.0 * Double(lines.count)), lines.count - 1)]
    }
}
