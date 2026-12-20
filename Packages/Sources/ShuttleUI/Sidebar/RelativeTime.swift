// Copied from Clarc (https://github.com/ttnear/Clarc), Clarc/Views/Sidebar/ProjectSidebarView.swift (SidebarRelativeTime), Apache License 2.0. Changed: formats through the given calendar, year with month and day.

import Foundation

nonisolated enum RelativeTime {
    static func string(for date: Date, now: Date, calendar: Calendar) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar,
                                     timeZone: calendar.timeZone)
        if seconds < 6 * 86_400 { return date.formatted(style.weekday(.abbreviated)) }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(style.month(.abbreviated).day())
        }
        return date.formatted(style.month(.abbreviated).day().year())
    }
}
