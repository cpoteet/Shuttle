import Foundation
import Testing
@testable import ShuttleUI

struct RelativeTimeTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    /// Wednesday 18 June 2025, 12:00 UTC.
    private static let now = Date(timeIntervalSince1970: 1_750_248_000)

    private static func string(secondsAgo: TimeInterval) -> String {
        RelativeTime.string(for: now.addingTimeInterval(-secondsAgo), now: now, calendar: calendar)
    }

    @Test func underAMinuteIsNow() {
        #expect(Self.string(secondsAgo: 0) == "now")
        #expect(Self.string(secondsAgo: 59) == "now")
    }

    @Test func aFutureDateIsNow() {
        #expect(Self.string(secondsAgo: -300) == "now")
    }

    @Test func minutesWithinTheHour() {
        #expect(Self.string(secondsAgo: 60) == "1m")
        #expect(Self.string(secondsAgo: 5 * 60 + 30) == "5m")
        #expect(Self.string(secondsAgo: 3599) == "59m")
    }

    @Test func hoursWithinTheDay() {
        #expect(Self.string(secondsAgo: 3600) == "1h")
        #expect(Self.string(secondsAgo: 2 * 3600 + 59 * 60) == "2h")
        #expect(Self.string(secondsAgo: 86_399) == "23h")
    }

    @Test func weekdayWithinSixDays() {
        #expect(Self.string(secondsAgo: 86_400) == "Tue")
        #expect(Self.string(secondsAgo: 5 * 86_400) == "Fri")
        #expect(Self.string(secondsAgo: 6 * 86_400 - 1) == "Thu")
    }

    @Test func monthAndDayWithinTheYear() {
        #expect(Self.string(secondsAgo: 6 * 86_400) == "Jun 12")
        #expect(Self.string(secondsAgo: 160 * 86_400) == "Jan 9")
    }

    @Test func earlierYearsShowTheYear() {
        #expect(Self.string(secondsAgo: 200 * 86_400) == "Nov 30, 2024")
    }

    @Test func usesTheCalendarsTimeZone() {
        var tokyo = Self.calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let date = Self.now.addingTimeInterval(-6 * 86_400 - 13 * 3600)
        #expect(RelativeTime.string(for: date, now: Self.now, calendar: Self.calendar) == "Jun 11")
        #expect(RelativeTime.string(for: date, now: Self.now, calendar: tokyo) == "Jun 12")
    }
}
