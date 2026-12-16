import Foundation
import PercolatorProtocol

/// A date field's values (#1420, spec `docs/internals/panels.md` Form): `yyyy-MM-dd` (Gregorian, whatever the person's
/// calendar) or, with `time`, ISO 8601 with its offset. The view shows what `date` reads; a submit sends only a value it
/// reads (else null), so the program never gets a date the person didn't see.
public enum PanelFormDates {
    /// The date `value` shows: `yyyy-MM-dd` as that day in `timeZone`, else any ISO 8601 date and time (either way for
    /// both kinds). nil when there is none or it doesn't read.
    public static func date(_ value: JSONValue?, timeZone: TimeZone = .current) -> Date? {
        guard let text = value?.stringValue, !text.isEmpty else { return nil }
        return day(text, timeZone: timeZone) ?? PanelDate.parse(text)
    }

    /// The value a date field writes: `yyyy-MM-dd` of the day in `timeZone`, or with `time` ISO 8601 with its offset.
    public static func value(_ date: Date, time: Bool, timeZone: TimeZone = .current) -> JSONValue {
        if time {
            let style = Date.ISO8601FormatStyle(
                dateSeparator: .dash, dateTimeSeparator: .standard, timeSeparator: .colon, timeZoneSeparator: .colon,
                includingFractionalSeconds: false, timeZone: timeZone)
            return .string(date.formatted(style))
        }
        let parts = gregorian(timeZone).dateComponents([.year, .month, .day], from: date)
        return .string(String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
    }

    private static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func day(_ text: String, timeZone: TimeZone) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.count == 10, parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        let calendar = gregorian(timeZone)
        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }
}
