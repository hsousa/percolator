import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelFormDates` (#1420): the values a date field reads and writes.
@Suite(.timeLimit(.minutes(1))) struct PanelFormDatesTests {
    static let auckland = TimeZone(identifier: "Pacific/Auckland")!

    static var aucklandCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = auckland
        return calendar
    }

    @Test func aDayRoundTripsInTheTimeZone() throws {
        let date = try #require(PanelFormDates.date(.string("2026-12-16"), timeZone: Self.auckland))
        #expect(Self.aucklandCalendar.dateComponents([.year, .month, .day, .hour], from: date)
            == DateComponents(year: 2026, month: 12, day: 16, hour: 0))
        #expect(PanelFormDates.value(date, time: false, timeZone: Self.auckland) == .string("2026-12-16"))
        // Late in the day there is still that day, not UTC's.
        let late = try #require(Self.aucklandCalendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 23)))
        #expect(PanelFormDates.value(late, time: false, timeZone: Self.auckland) == .string("2026-12-16"))
    }

    @Test func aDateAndTimeIsISOWithItsOffset() throws {
        let date = try #require(PanelFormDates.date(.string("2026-12-16T09:30:00Z"), timeZone: Self.auckland))
        #expect(date == Date(timeIntervalSince1970: 1_797_413_400))
        let written = PanelFormDates.value(date, time: true, timeZone: Self.auckland)
        #expect(written == .string("2026-12-16T22:30:00+13:00"))
        #expect(PanelFormDates.date(written, timeZone: Self.auckland) == date)
    }

    @Test func emptyOrBadDatesReadNone() {
        #expect(PanelFormDates.date(nil) == nil)
        #expect(PanelFormDates.date(.string("")) == nil)
        #expect(PanelFormDates.date(.string("2026-02-30")) == nil)
        #expect(PanelFormDates.date(.string("soon")) == nil)
        #expect(PanelFormDates.date(.bool(true)) == nil)
    }
}
