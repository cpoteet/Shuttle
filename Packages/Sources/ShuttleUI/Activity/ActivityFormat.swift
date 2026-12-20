import Foundation

// See docs/notes/implementation-notes.md#activity-panel
public nonisolated enum ActivityFormat {
    public static func elapsed(seconds: Double) -> String {
        let total = seconds.isFinite ? max(Int(seconds), 0) : 0
        let hours = total / 3_600
        let minutes = total % 3_600 / 60
        let secs = total % 60
        if hours > 0 { return "\(hours):\(twoDigits(minutes)):\(twoDigits(secs))" }
        return "\(minutes):\(twoDigits(secs))"
    }

    public static func tokens(_ count: Int) -> String {
        guard count >= 1_000 else { return "\(max(count, 0))" }
        let units: [(size: Int, suffix: String)] = [(1_000, "K"), (1_000_000, "M"), (1_000_000_000, "B")]
        for (index, unit) in units.enumerated() {
            let isLast = index == units.count - 1
            let tenths = (count * 10 + unit.size / 2) / unit.size
            if tenths < 1_000 {
                let decimal = tenths % 10 == 0 ? "" : ".\(tenths % 10)"
                return "\(tenths / 10)\(decimal)\(unit.suffix)"
            }
            let whole = (count + unit.size / 2) / unit.size
            if whole < 1_000 || isLast { return "\(whole)\(unit.suffix)" }
        }
        return "\(count)"
    }

    public static func active(ms: Int) -> String {
        let seconds = max(ms, 0) / 1_000
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3_600 { return "\(seconds / 60)m" }
        return "\(seconds / 3_600)h \(seconds % 3_600 / 60)m"
    }

    public static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite else { return "0%" }
        return "\(max(Int((fraction * 100).rounded()), 0))%"
    }

    public static func lines(added: Int, removed: Int) -> String {
        "+\(added) \u{2212}\(removed)"
    }

    public static func resets(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let time = formatter("jmm", calendar: calendar, locale: locale).string(from: date)
            .replacingOccurrences(of: "\u{202F}", with: " ")
        if calendar.isDate(date, inSameDayAs: now) { return "Resets at \(time)" }
        let day = formatter("MMMd", calendar: calendar, locale: locale).string(from: date)
        return "Resets \(day), \(time)"
    }

    public static func updated(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent,
                               locale: Locale = .autoupdatingCurrent) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Updated just now" }
        if seconds < 3_600 { return "Updated \(Int(seconds / 60))m ago" }
        if seconds < 86_400 { return "Updated \(Int(seconds / 3_600))h ago" }
        return "Updated " + formatter("MMMd", calendar: calendar, locale: locale).string(from: date)
    }

    public static func isStale(_ readAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(readAt) > 300
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    private static func formatter(_ template: String, calendar: Calendar, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}
