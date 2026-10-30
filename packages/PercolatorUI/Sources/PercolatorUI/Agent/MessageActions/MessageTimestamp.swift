import Foundation

/// How a message's time reads in its toolbar and tooltip. Pure, so the wording is tested; `now`, `locale` and `timeZone`
/// are injected for that.
public enum MessageTimestamp {
    /// The toolbar label: "just now", "18 minutes ago", "Yesterday 14:05", "Monday 14:05", "Oct 12", "Oct 12, 2025".
    /// Under a day it is relative (floored); beyond, it goes by calendar day in `timeZone`. A date on the same calendar
    /// day stays relative even past 24 h (a 25-hour fall-back day). A future date reads as now.
    public static func label(_ date: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 { return String(localized: "just now", bundle: #bundle) }
        if elapsed < 86400 { return relative(elapsed, locale: locale) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        let daysBack = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let time = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).hour().minute()
        switch daysBack {
        case 0:
            return relative(elapsed, locale: locale)
        case 1:
            let clock = date.formatted(time)
            return String(localized: "Yesterday \(clock)", bundle: #bundle)
        case 2...6:
            return date.formatted(time.weekday(.wide))
        default:
            let day = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).month(.abbreviated).day()
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            return date.formatted(sameYear ? day : day.year())
        }
    }

    /// "N minutes ago" under an hour, "N hours ago" under a day; `elapsed` is at least 60 s.
    private static func relative(_ elapsed: TimeInterval, locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .numeric
        formatter.locale = locale
        let components = elapsed < 3600
            ? DateComponents(minute: -Int(elapsed / 60)) : DateComponents(hour: -Int(elapsed / 3600))
        return formatter.localizedString(from: components)
    }

    /// The full date and time, for the tooltip and the accessibility value.
    public static func detail(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return date.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: locale, calendar: calendar, timeZone: timeZone))
    }
}
