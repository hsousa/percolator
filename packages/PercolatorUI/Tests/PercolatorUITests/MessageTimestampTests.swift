import Foundation
import Testing
@testable import PercolatorUI

@Suite struct MessageTimestampTests {
    static let locale = Locale(identifier: "en_US")
    static let zone = TimeZone(identifier: "Europe/Lisbon")!

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0, in zone: TimeZone = zone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    /// Friday 2026-10-30 15:00 in Lisbon.
    static let now = date(2026, 10, 30, 15)

    /// ICU puts a narrow no-break space before AM/PM; compare as plain spaces.
    static func label(_ date: Date, now: Date = now, locale: Locale = locale, zone: TimeZone = zone) -> String {
        MessageTimestamp.label(date, now: now, locale: locale, timeZone: zone).replacing("\u{202F}", with: " ")
    }

    static func detail(_ date: Date, locale: Locale = locale, zone: TimeZone = zone) -> String {
        MessageTimestamp.detail(date, locale: locale, timeZone: zone).replacing("\u{202F}", with: " ")
    }

    @Test func underAMinuteIsJustNow() {
        #expect(Self.label(Self.now) == "just now")
        #expect(Self.label(Self.now.addingTimeInterval(-59)) == "just now")
    }

    @Test func aFutureDateCountsAsZeroSeconds() {
        #expect(Self.label(Self.now.addingTimeInterval(120)) == "just now")
    }

    @Test func minutesAreFlooredUpToAnHour() {
        #expect(Self.label(Self.now.addingTimeInterval(-60)) == "1 minute ago")
        #expect(Self.label(Self.now.addingTimeInterval(-18 * 60)) == "18 minutes ago")
        #expect(Self.label(Self.now.addingTimeInterval(-(59 * 60 + 59))) == "59 minutes ago")
    }

    @Test func hoursAreFlooredUpToADay() {
        #expect(Self.label(Self.now.addingTimeInterval(-3600)) == "1 hour ago")
        #expect(Self.label(Self.now.addingTimeInterval(-(23 * 3600 + 59 * 60))) == "23 hours ago")
    }

    @Test func yesterdayShowsTheTimeOnceADayHasPassed() {
        #expect(Self.label(Self.date(2026, 10, 29, 14, 5)) == "Yesterday 2:05 PM")
    }

    @Test func underADayIsRelativeEvenAcrossMidnight() {
        #expect(Self.label(Self.date(2026, 10, 29, 16)) == "23 hours ago")
    }

    @Test func exactlyADayBackIsYesterday() {
        #expect(Self.label(Self.now.addingTimeInterval(-86400)) == "Yesterday 3:00 PM")
    }

    /// Lisbon's clocks go back from 02:00 to 01:00 on 2026-10-25, so that calendar day lasts 25 hours.
    @Test func aDayOldOnAFallBackDayReadsInHours() {
        let date = Self.date(2026, 10, 25, 0, 30)
        #expect(Self.label(date, now: date.addingTimeInterval(86400)) == "24 hours ago")
    }

    @Test func twoToSixDaysBackShowTheWeekday() {
        #expect(Self.label(Self.date(2026, 10, 26, 14, 5)) == "Monday 2:05 PM")
        #expect(Self.label(Self.date(2026, 10, 24, 9, 30)) == "Saturday 9:30 AM")
    }

    @Test func theWeekdayBandIsNotSkewedByTheDSTChange() {
        #expect(Self.label(Self.date(2026, 10, 24, 14, 5), now: Self.date(2026, 10, 27, 15)) == "Saturday 2:05 PM")
    }

    @Test func sevenDaysBackShowsTheDate() {
        #expect(Self.label(Self.date(2026, 10, 23, 14, 5)) == "Oct 23")
    }

    @Test func olderInTheSameYearShowsMonthAndDay() {
        #expect(Self.label(Self.date(2026, 1, 2, 8)) == "Jan 2")
    }

    @Test func aPreviousYearAddsTheYear() {
        #expect(Self.label(Self.date(2025, 10, 12, 8)) == "Oct 12, 2025")
    }

    @Test func aTwentyFourHourLocaleUsesThatClock() {
        let british = Locale(identifier: "en_GB")
        #expect(Self.label(Self.date(2026, 10, 29, 14, 5), locale: british) == "Yesterday 14:05")
        #expect(Self.label(Self.date(2026, 10, 26, 14, 5), locale: british) == "Monday 14:05")
    }

    @Test func theDayBoundaryFollowsTheTimeZone() {
        let utc = TimeZone(identifier: "UTC")!
        let newYork = TimeZone(identifier: "America/New_York")!
        let date = Self.date(2026, 10, 29, 23, 30, in: utc)
        let now = Self.date(2026, 10, 31, 0, 30, in: utc)
        #expect(Self.label(date, now: now, zone: utc) == "Thursday 11:30 PM")
        #expect(Self.label(date, now: now, zone: newYork) == "Yesterday 7:30 PM")
    }

    @Test func detailIsTheFullDateAndTime() {
        #expect(Self.detail(Self.date(2026, 10, 29, 14, 5, 9)) == "Thursday, October 29, 2026 at 2:05:09 PM")
    }

    @Test func detailFollowsTheTimeZone() {
        let instant = Self.date(2026, 10, 29, 23, 30, 0, in: TimeZone(identifier: "UTC")!)
        #expect(Self.detail(instant, zone: TimeZone(identifier: "Asia/Tokyo")!).contains("Friday"))
    }

    /// Instant is Dec 31 2025 in New York but Jan 1 2026 in UTC; the year is only shown when it differs from now's year in that zone.
    @Test func theYearAndDayFollowTheTimeZone() {
        let utc = TimeZone(identifier: "UTC")!
        let newYork = TimeZone(identifier: "America/New_York")!
        let date = Self.date(2026, 1, 1, 2, in: utc)
        let now = Self.date(2026, 1, 15, 12, in: utc)
        #expect(Self.label(date, now: now, zone: newYork) == "Dec 31, 2025")
        #expect(Self.label(date, now: now, zone: utc) == "Jan 1")
    }
}
