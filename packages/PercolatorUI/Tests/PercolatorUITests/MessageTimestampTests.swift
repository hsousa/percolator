import Foundation
import Testing
@testable import PercolatorUI

/// The strings are the system's (`Date.AnchoredRelativeFormatStyle`, `DateFormatter`), pinned as the SDK renders them.
@Suite(.timeLimit(.minutes(1))) struct MessageTimestampTests {
    static let locale = Locale(identifier: "en_US")
    static let british = Locale(identifier: "en_GB")
    static let portuguese = Locale(identifier: "pt_PT")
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

    /// The system's named form; it rounds, so under 30 s is still "this minute".
    @Test func underHalfAMinuteIsThisMinute() {
        #expect(Self.label(Self.now) == "This minute")
        #expect(Self.label(Self.now.addingTimeInterval(-29)) == "This minute")
        #expect(Self.label(Self.now, locale: Self.portuguese) == "Este minuto")
    }

    @Test func aFutureDateReadsAsNow() {
        #expect(Self.label(Self.now.addingTimeInterval(120)) == "This minute")
        #expect(Self.label(Self.now.addingTimeInterval(86400 * 3)) == "This minute")
    }

    /// The system rounds to the nearest minute.
    @Test func minutesAreRoundedUpToAnHour() {
        #expect(Self.label(Self.now.addingTimeInterval(-30)) == "1 minute ago")
        #expect(Self.label(Self.now.addingTimeInterval(-59)) == "1 minute ago")
        #expect(Self.label(Self.now.addingTimeInterval(-90)) == "2 minutes ago")
        #expect(Self.label(Self.now.addingTimeInterval(-18 * 60)) == "18 minutes ago")
        #expect(Self.label(Self.now.addingTimeInterval(-(59 * 60 + 59))) == "1 hour ago")
    }

    @Test func minutesInOtherLocales() {
        let date = Self.now.addingTimeInterval(-18 * 60)
        #expect(Self.label(date, locale: Self.british) == "18 minutes ago")
        #expect(Self.label(date, locale: Self.portuguese) == "Há 18 minutos")
    }

    @Test func hoursAreRoundedUpToADay() {
        #expect(Self.label(Self.now.addingTimeInterval(-3600)) == "1 hour ago")
        #expect(Self.label(Self.now.addingTimeInterval(-3 * 3600)) == "3 hours ago")
        #expect(Self.label(Self.now.addingTimeInterval(-(23 * 3600 + 59 * 60))) == "24 hours ago")
    }

    @Test func yesterdayShowsTheTimeOnceADayHasPassed() {
        #expect(Self.label(Self.date(2026, 10, 29, 14, 5)) == "Yesterday at 2:05 PM")
    }

    @Test func yesterdayInOtherLocales() {
        let date = Self.date(2026, 10, 29, 14, 5)
        #expect(Self.label(date, locale: Self.british) == "Yesterday at 14:05")
        #expect(Self.label(date, locale: Self.portuguese) == "Ontem, 14:05")
        #expect(Self.label(date, locale: Locale(identifier: "fr_FR")) == "Hier à 14:05")
        #expect(Self.label(date, locale: Locale(identifier: "es_ES")) == "Ayer, 14:05")
    }

    /// Quarter- and half-hour zones keep the message's wall clock.
    @Test func yesterdayInAFractionalHourZone() {
        for identifier in ["Asia/Kathmandu", "America/St_Johns"] {
            let zone = TimeZone(identifier: identifier)!
            let date = Self.date(2026, 10, 29, 14, 5, in: zone)
            let now = Self.date(2026, 10, 30, 15, in: zone)
            #expect(Self.label(date, now: now, zone: zone) == "Yesterday at 2:05 PM", "\(identifier)")
        }
    }

    /// Local mean times were not whole minutes (Monrovia -0:44:30, Helsinki +1:39:49); the minute shown is still the
    /// message's own.
    @Test func yesterdayInAZoneWithASecondsOffset() {
        for (identifier, year) in [("Africa/Monrovia", 1960), ("Europe/Helsinki", 1920)] {
            let zone = TimeZone(identifier: identifier)!
            let date = Self.date(year, 3, 9, 14, 5, in: zone)
            let now = Self.date(year, 3, 10, 15, in: zone)
            #expect(Self.label(date, now: now, zone: zone) == "Yesterday at 2:05 PM", "\(identifier)")
        }
    }

    @Test func underADayIsRelativeEvenAcrossMidnight() {
        #expect(Self.label(Self.date(2026, 10, 29, 16)) == "23 hours ago")
    }

    @Test func exactlyADayBackIsYesterday() {
        #expect(Self.label(Self.now.addingTimeInterval(-86400)) == "Yesterday at 3:00 PM")
    }

    /// Lisbon's clocks go back from 02:00 to 01:00 on 2026-10-25, so that calendar day lasts 25 hours.
    @Test func aDayOldOnAFallBackDayReadsInHours() {
        let date = Self.date(2026, 10, 25, 0, 30)
        #expect(Self.label(date, now: date.addingTimeInterval(86400)) == "24 hours ago")
    }

    /// Both 01:30s of the fall-back day (summer time, then an hour later in winter time) read as their own wall clock.
    @Test func yesterdayOnAFallBackDayKeepsItsWallClock() {
        let summer = Self.date(2026, 10, 25, 1, 30)
        let winter = summer.addingTimeInterval(3600)
        let now = Self.date(2026, 10, 26, 10)
        #expect(Self.label(summer, now: now) == "Yesterday at 1:30 AM")
        #expect(Self.label(winter, now: now) == "Yesterday at 1:30 AM")
    }

    /// `DateFormatter`'s relative words follow the real clock; the label must follow the injected `now` only.
    @Test func yesterdayDoesNotDependOnTheRealClock() {
        let now = Self.date(2020, 3, 10, 15)
        #expect(Self.label(Self.date(2020, 3, 9, 14, 5), now: now) == "Yesterday at 2:05 PM")
        #expect(Self.label(Self.date(2020, 3, 8, 14, 5), now: now) == "Mar 8, 2020 at 2:05 PM")
        // An hour ago by the real clock is today for it, but yesterday for a `now` a day later. The zone puts the
        // message near noon, so the two are one calendar day apart there at any real time of day.
        let date = Date().addingTimeInterval(-3600)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let zone = TimeZone(secondsFromGMT: (12 - utc.component(.hour, from: date)) * 3600)!
        #expect(Self.label(date, now: date.addingTimeInterval(86400 + 3600), zone: zone).hasPrefix("Yesterday at "))
    }

    /// The real clock reads a day behind first, then the real time: the day turned over mid-format, so it formats again.
    @Test func yesterdayRetriesWhenTheRealDayTurnsOver() {
        final class Clock {
            var reads = 0
            func read() -> Date {
                reads += 1
                return reads == 1 ? Date().addingTimeInterval(-86400) : Date()
            }
        }
        let clock = Clock()
        let label = MessageTimestamp.label(
            Self.date(2026, 10, 29, 14, 5), now: Self.now, locale: Self.locale, timeZone: Self.zone, clock: clock.read
        ).replacing("\u{202F}", with: " ")
        #expect(label == "Yesterday at 2:05 PM")
        #expect(clock.reads > 2)
    }

    @Test func twoOrMoreDaysBackShowTheDateAndTime() {
        #expect(Self.label(Self.date(2026, 10, 28, 14, 5)) == "Oct 28, 2026 at 2:05 PM")
        #expect(Self.label(Self.date(2026, 10, 27, 14, 5)) == "Oct 27, 2026 at 2:05 PM")
        #expect(Self.label(Self.date(2026, 10, 24, 9, 30)) == "Oct 24, 2026 at 9:30 AM")
    }

    @Test func threeDaysBackInOtherLocales() {
        let date = Self.date(2026, 10, 27, 14, 5)
        #expect(Self.label(date, locale: Self.british) == "27 Oct 2026 at 14:05")
        #expect(Self.label(date, locale: Self.portuguese) == "27/10/2026, 14:05")
    }

    @Test func theDayCountIsNotSkewedByTheDSTChange() {
        #expect(Self.label(Self.date(2026, 10, 24, 14, 5), now: Self.date(2026, 10, 27, 15)) == "Oct 24, 2026 at 2:05 PM")
    }

    @Test func sevenDaysBackShowsTheDate() {
        #expect(Self.label(Self.date(2026, 10, 23, 14, 5)) == "Oct 23, 2026 at 2:05 PM")
    }

    @Test func olderInTheSameYearKeepsTheYear() {
        #expect(Self.label(Self.date(2026, 1, 2, 8)) == "Jan 2, 2026 at 8:00 AM")
    }

    @Test func aPreviousYear() {
        let date = Self.date(2025, 10, 12, 8)
        #expect(Self.label(date) == "Oct 12, 2025 at 8:00 AM")
        #expect(Self.label(date, locale: Self.british) == "12 Oct 2025 at 08:00")
        #expect(Self.label(date, locale: Self.portuguese) == "12/10/2025, 08:00")
    }

    @Test func aTwentyFourHourLocaleUsesThatClock() {
        #expect(Self.label(Self.date(2026, 10, 29, 14, 5), locale: Self.british) == "Yesterday at 14:05")
        #expect(Self.label(Self.date(2026, 10, 26, 14, 5), locale: Self.british) == "26 Oct 2026 at 14:05")
    }

    @Test func theDayBoundaryFollowsTheTimeZone() {
        let utc = TimeZone(identifier: "UTC")!
        let newYork = TimeZone(identifier: "America/New_York")!
        let date = Self.date(2026, 10, 29, 23, 30, in: utc)
        let now = Self.date(2026, 10, 31, 0, 30, in: utc)
        #expect(Self.label(date, now: now, zone: utc) == "Oct 29, 2026 at 11:30 PM")
        #expect(Self.label(date, now: now, zone: newYork) == "Yesterday at 7:30 PM")
    }

    @Test func detailIsTheFullDateAndTime() {
        #expect(Self.detail(Self.date(2026, 10, 29, 14, 5, 9)) == "Thursday, October 29, 2026 at 2:05:09 PM")
    }

    @Test func detailFollowsTheTimeZone() {
        let instant = Self.date(2026, 10, 29, 23, 30, 0, in: TimeZone(identifier: "UTC")!)
        #expect(Self.detail(instant, zone: TimeZone(identifier: "Asia/Tokyo")!).contains("Friday"))
    }

    /// Instant is Dec 31 2025 in New York but Jan 1 2026 in UTC.
    @Test func theYearAndDayFollowTheTimeZone() {
        let utc = TimeZone(identifier: "UTC")!
        let newYork = TimeZone(identifier: "America/New_York")!
        let date = Self.date(2026, 1, 1, 2, in: utc)
        let now = Self.date(2026, 1, 15, 12, in: utc)
        #expect(Self.label(date, now: now, zone: newYork) == "Dec 31, 2025 at 9:00 PM")
        #expect(Self.label(date, now: now, zone: utc) == "Jan 1, 2026 at 2:00 AM")
    }

    /// A cache of its own, deaf to the default centre: the system and the settings-change test post there (#726).
    static func isolatedCache(limit: Int = 16) -> (DateFormatterCache, NotificationCenter) {
        let center = NotificationCenter()
        return (DateFormatterCache(limit: limit, center: center), center)
    }

    /// #639: the toolbar label re-renders on every row pass and every 30 s; a `DateFormatter` is built once per locale,
    /// zone and style, not per call. A fixed clock, so the count can't depend on when it runs (#726).
    @Test func formattersAreBuiltOncePerLocaleZoneAndStyle() {
        let (cache, _) = Self.isolatedCache()
        let clock = { Self.now }
        func label(_ date: Date, locale: Locale = Self.locale, zone: TimeZone = Self.zone) -> String {
            MessageTimestamp.label(date, now: Self.now, locale: locale, timeZone: zone, clock: clock, formatters: cache)
                .replacing("\u{202F}", with: " ")
        }
        #expect(label(Self.date(2026, 10, 27, 14, 5)) == "Oct 27, 2026 at 2:05 PM")
        #expect(label(Self.date(2026, 10, 20, 9, 0)) == "Oct 20, 2026 at 9:00 AM")
        #expect(label(Self.date(2026, 10, 27, 14, 5)) == "Oct 27, 2026 at 2:05 PM")
        #expect(cache.created == 1)
        #expect(label(Self.date(2026, 10, 27, 14, 5), locale: Self.portuguese) != label(Self.date(2026, 10, 27, 14, 5)))
        #expect(cache.created == 2)
        _ = label(Self.date(2026, 10, 27, 14, 5), zone: TimeZone(identifier: "America/New_York")!)
        #expect(cache.created == 3)
        // Yesterday's relative formatter is its own, and reused across the retry loop and calls.
        // The words follow the real day (`yesterdayDoesNotDependOnTheRealClock`); only the count matters here.
        _ = label(Self.date(2026, 10, 29, 14, 5))
        // #726: a system notice on the default centre (or a parallel test posting one) leaves this cache alone.
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        _ = label(Self.date(2026, 10, 29, 9, 30))
        #expect(cache.created == 4)
    }

    /// #726: just after and just before midnight by the real clock, every "yesterday" label in one locale and zone
    /// shares one relative formatter (the fixed-offset zone comes from the message, never from the clock).
    @Test(arguments: [
        MessageTimestampTests.date(2026, 10, 31, 0, 0, 5),
        MessageTimestampTests.date(2026, 10, 30, 23, 59, 59),
        MessageTimestampTests.date(2026, 11, 16, 0, 10),
    ])
    func yesterdayBuildsOneFormatterAroundMidnight(_ realNow: Date) {
        let (cache, _) = Self.isolatedCache()
        for date in [Self.date(2026, 10, 29, 14, 5), Self.date(2026, 10, 29, 0, 0), Self.date(2026, 10, 29, 23, 59)] {
            _ = MessageTimestamp.label(
                date, now: Self.now, locale: Self.locale, timeZone: Self.zone, clock: { realNow }, formatters: cache)
        }
        #expect(cache.created == 1)
        #expect(cache.count == 1)
    }

    /// The environment's locale and zone can be the autoupdating ones, which compare equal across a settings change: the
    /// cache starts over when the system zone or locale changes.
    @Test(arguments: [Notification.Name.NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification])
    func theFormatterCacheStartsOverWhenSystemSettingsChange(_ name: Notification.Name) {
        let (cache, center) = Self.isolatedCache()
        let date = Self.date(2026, 10, 27, 14, 5)
        func format() {
            _ = MessageTimestamp.label(
                date, now: Self.now, locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent, clock: Date.init, formatters: cache)
        }
        format()
        format()
        #expect(cache.created == 1)
        center.post(name: name, object: nil)
        format()
        #expect(cache.created == 2)
    }

    @Test func theFormatterCacheStaysBounded() {
        let (cache, _) = Self.isolatedCache(limit: 2)
        let date = Self.date(2026, 10, 27, 14, 5)
        for identifier in ["en_US", "pt_PT", "en_GB", "en_US"] {
            _ = MessageTimestamp.label(
                date, now: Self.now, locale: Locale(identifier: identifier), timeZone: Self.zone, clock: Date.init, formatters: cache)
        }
        #expect(cache.count <= 2)
        #expect(cache.created == 4)
    }
}
