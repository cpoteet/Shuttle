import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

struct ActivityFormatTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = locale
        return calendar
    }()

    private static let locale = Locale(identifier: "en_US_POSIX")

    /// Sunday 20 December 2026, 09:00 UTC.
    private static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 9))!

    private static func date(month: Int, day: Int, hour: Int, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private static func updated(secondsAgo: TimeInterval) -> String {
        ActivityFormat.updated(now.addingTimeInterval(-secondsAgo), now: now, calendar: calendar, locale: locale)
    }

    @Test func elapsedUnderAMinute() {
        #expect(ActivityFormat.elapsed(seconds: 25) == "0:25")
    }

    @Test func elapsedMinutesAndSeconds() {
        #expect(ActivityFormat.elapsed(seconds: 108) == "1:48")
    }

    @Test func elapsedWithHours() {
        #expect(ActivityFormat.elapsed(seconds: 3_723) == "1:02:03")
    }

    @Test func elapsedDropsFractionsAndNegatives() {
        #expect(ActivityFormat.elapsed(seconds: 25.9) == "0:25")
        #expect(ActivityFormat.elapsed(seconds: -3) == "0:00")
    }

    @Test func tokensUnderAThousand() {
        #expect(ActivityFormat.tokens(950) == "950")
    }

    @Test func tokensThousandsRoundHalfUp() {
        #expect(ActivityFormat.tokens(1_250) == "1.3K")
    }

    @Test func tokensHundredsOfThousandsHaveNoDecimal() {
        #expect(ActivityFormat.tokens(812_400) == "812K")
    }

    @Test func tokensMillions() {
        #expect(ActivityFormat.tokens(4_200_000) == "4.2M")
        #expect(ActivityFormat.tokens(16_600_000) == "16.6M")
    }

    @Test func tokensDropAZeroDecimal() {
        #expect(ActivityFormat.tokens(2_000) == "2K")
    }

    @Test func tokensRollOverToTheNextUnit() {
        #expect(ActivityFormat.tokens(999_950) == "1M")
        #expect(ActivityFormat.tokens(99_960) == "100K")
    }

    @Test func activeSeconds() {
        #expect(ActivityFormat.active(ms: 45_000) == "45s")
    }

    @Test func activeMinutes() {
        #expect(ActivityFormat.active(ms: 420_000) == "7m")
    }

    @Test func activeHoursAndMinutes() {
        #expect(ActivityFormat.active(ms: 4_320_000) == "1h 12m")
    }

    @Test func percentRounds() {
        #expect(ActivityFormat.percent(0.04) == "4%")
        #expect(ActivityFormat.percent(0.926) == "93%")
    }

    @Test func linesUseAMinusSign() {
        #expect(ActivityFormat.lines(added: 214, removed: 38) == "+214 \u{2212}38")
    }

    @Test func resetsLaterToday() {
        let text = ActivityFormat.resets(Self.date(month: 12, day: 20, hour: 13), now: Self.now,
                                         calendar: Self.calendar, locale: Self.locale)
        #expect(text == "Resets at 1:00 PM")
    }

    @Test func resetsOnAnotherDay() {
        let text = ActivityFormat.resets(Self.date(month: 12, day: 25, hour: 10), now: Self.now,
                                         calendar: Self.calendar, locale: Self.locale)
        #expect(text == "Resets Dec 25, 10:00 AM")
    }

    @Test func windowWhoseResetHasPassedDropsItsResetLine() {
        func window(resetsAt: Date?) -> UsageWindow {
            UsageWindow(key: "five_hour", title: "5-hour limit", fraction: 0.76, resetsAt: resetsAt, severity: .normal)
        }
        func line(_ window: UsageWindow) -> String? {
            UsageWindowRow.resetLine(window, now: Self.now, calendar: Self.calendar, locale: Self.locale)
        }
        let upcoming = window(resetsAt: Self.date(month: 12, day: 20, hour: 13))
        #expect(line(upcoming) == "Resets at 1:00 PM")
        #expect(!UsageWindowRow.hasReset(upcoming, now: Self.now))

        let passed = window(resetsAt: Self.date(month: 12, day: 20, hour: 8))
        #expect(line(passed) == nil)
        #expect(UsageWindowRow.hasReset(passed, now: Self.now))
        #expect(UsageWindowRow.hasReset(window(resetsAt: Self.now), now: Self.now))

        let undated = window(resetsAt: nil)
        #expect(line(undated) == nil)
        #expect(!UsageWindowRow.hasReset(undated, now: Self.now))
    }

    @Test func updatedJustNow() {
        #expect(Self.updated(secondsAgo: 0) == "Updated just now")
        #expect(Self.updated(secondsAgo: 59) == "Updated just now")
        #expect(Self.updated(secondsAgo: -30) == "Updated just now")
    }

    @Test func updatedMinutesAgo() {
        #expect(Self.updated(secondsAgo: 12 * 60) == "Updated 12m ago")
    }

    @Test func updatedHoursAgo() {
        #expect(Self.updated(secondsAgo: 2 * 3_600 + 59) == "Updated 2h ago")
    }

    @Test func updatedPastADayShowsTheDate() {
        #expect(Self.updated(secondsAgo: 2 * 86_400) == "Updated Dec 18")
    }

    @Test func staleAfterFiveMinutes() {
        #expect(!ActivityFormat.isStale(Self.now.addingTimeInterval(-300), now: Self.now))
        #expect(ActivityFormat.isStale(Self.now.addingTimeInterval(-301), now: Self.now))
    }
}
