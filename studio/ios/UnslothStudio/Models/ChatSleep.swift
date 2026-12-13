// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import Foundation

/// When a chat put to sleep comes back: at a time, or when its reply ends.
/// Written to the server as the web app writes it (`sleepUntil` in epoch
/// milliseconds, or `sleepEvent: "run"`).
enum SleepTarget: Equatable {
    case until(Date)
    case replyEnds

    /// The `PATCH /api/chat/threads/{id}` body, with the other field cleared.
    var patch: [String: Any] {
        switch self {
        case .until(let date): return ["sleepUntil": date.milliseconds, "sleepEvent": NSNull()]
        case .replyEnds: return ["sleepUntil": NSNull(), "sleepEvent": "run"]
        }
    }

    /// The banner once the chat is asleep, as the web app's toast.
    func confirmation(now: Date) -> String {
        switch self {
        case .until(let date): return "Sleeping until \(SleepTime.text(date, now: now))"
        case .replyEnds: return "Sleeping until this chat finishes"
        }
    }
}

/// One of the web app's quick sleep times.
struct SleepPreset: Identifiable, Equatable {
    let id: String
    let title: String
    let date: Date

    private static let morningHour = 9
    private static let eveningHour = 18

    /// The web app's list: in 1 hour, in 3 hours, this evening (while it is
    /// later than 3 hours away), tomorrow morning, and next Monday morning
    /// (unless that is tomorrow).
    static func presets(now: Date, calendar: Calendar = .current) -> [SleepPreset] {
        let inThreeHours = now.addingTimeInterval(3 * 3600)
        var presets = [
            SleepPreset(id: "inHour", title: "In 1 hour", date: now.addingTimeInterval(3600)),
            SleepPreset(id: "inThreeHours", title: "In 3 hours", date: inThreeHours),
        ]
        if let evening = at(hour: eveningHour, daysAfter: 0, now: now, calendar: calendar), evening > inThreeHours {
            presets.append(SleepPreset(id: "thisEvening", title: "This evening", date: evening))
        }
        let tomorrow = at(hour: morningHour, daysAfter: 1, now: now, calendar: calendar)
        if let tomorrow {
            presets.append(SleepPreset(id: "tomorrow", title: "Tomorrow", date: tomorrow))
        }
        // Sunday is 1 in Calendar's weekdays and 0 in the web app's.
        let weekday = calendar.component(.weekday, from: now) - 1
        let daysToMonday = (8 - weekday) % 7 == 0 ? 7 : (8 - weekday) % 7
        if let nextWeek = at(hour: morningHour, daysAfter: daysToMonday, now: now, calendar: calendar),
           nextWeek != tomorrow {
            presets.append(SleepPreset(id: "nextWeek", title: "Next week", date: nextWeek))
        }
        return presets
    }

    /// Calendar days, not 24-hour steps: a daylight-saving day is 23 or 25 hours long.
    private static func at(hour: Int, daysAfter days: Int, now: Date, calendar: Calendar) -> Date? {
        guard let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) else { return nil }
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)
    }

    /// The custom picker starts at tomorrow morning, as in the web app.
    static func customStart(now: Date, calendar: Calendar = .current) -> Date {
        at(hour: morningHour, daysAfter: 1, now: now, calendar: calendar) ?? now.addingTimeInterval(86_400)
    }
}

enum SleepTime {
    /// "3:00 PM" today, "Tue 9:00 AM" within a week, "Dec 8, 9:00 AM" later,
    /// as the web app writes a wake time.
    static func text(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour().minute()
        if !calendar.isDate(date, inSameDayAs: now) {
            style = abs(date.timeIntervalSince(now)) < 7 * 86_400
                ? style.weekday(.abbreviated)
                : style.month(.abbreviated).day()
        }
        return date.formatted(style)
    }

    /// The next moment a chat sleeping until a time is due to come back, or
    /// nil when none is. A quarter second late, so the time has surely passed.
    static func nextWake(of times: [Date?], now: Date) -> Date? {
        times.compactMap { $0 }.filter { $0 > now }.min().map { $0.addingTimeInterval(0.25) }
    }
}
