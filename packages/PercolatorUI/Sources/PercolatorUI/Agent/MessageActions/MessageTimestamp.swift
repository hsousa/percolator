import Foundation

/// How a message's time reads in its toolbar and tooltip, in the system's own wording. Pure, so it is tested; `now`,
/// `locale` and `timeZone` are injected for that.
public enum MessageTimestamp {
    /// The toolbar label: "This minute", "18 minutes ago", "3 hours ago" (the system's relative style, rounded) under a
    /// day or on the same calendar day (a 25-hour fall-back day); then "Yesterday at 14:05" (Finder's relative date and
    /// time); then the medium date and short time, "Oct 27, 2026 at 2:05 PM". Calendar days are in `timeZone`; a future
    /// date reads as now.
    public static func label(_ date: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        label(date, now: now, locale: locale, timeZone: timeZone, clock: Date.init)
    }

    /// `clock` is the real clock `DateFormatter` compares with, a seam for the day turning over while formatting.
    static func label(_ date: Date, now: Date, locale: Locale, timeZone: TimeZone, clock: () -> Date) -> String {
        let date = min(date, now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        let daysBack = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if now.timeIntervalSince(date) < 86400 || daysBack == 0 {
            // Anchored on the message, formatting `now`: the other way round reads "In 18 minutes".
            return Date.AnchoredRelativeFormatStyle(
                anchor: date, allowedFields: [.minute, .hour], presentation: .named, unitsStyle: .wide,
                locale: locale, calendar: calendar, capitalizationContext: .beginningOfSentence
            ).format(now)
        }
        if daysBack == 1 { return yesterday(date, locale: locale, calendar: calendar, clock: clock) }
        return dateTimeFormatter(locale: locale, calendar: calendar, relative: false).string(from: date)
    }

    /// `DateFormatter`'s relative words ("Yesterday", "Ontem") compare with the real clock, not the injected `now`. So
    /// this formats a stand-in that is yesterday by the real clock with `date`'s wall-clock time, in a fixed-offset zone
    /// near `date`'s offset, in whole minutes (no DST gap can move the time, and every day there is 86400 s); the
    /// formatter judges "yesterday" in its own zone. The wall clock is read in `date`'s own zone, so a historical
    /// offset with seconds (Monrovia's -0:44:30) can't move the minute. Retried if the real day turns over while
    /// formatting.
    private static func yesterday(_ date: Date, locale: Locale, calendar: Calendar, clock: () -> Date) -> String {
        var fixed = calendar
        let offset = (calendar.timeZone.secondsFromGMT(for: date) / 60) * 60
        fixed.timeZone = TimeZone(secondsFromGMT: offset) ?? calendar.timeZone
        let time = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let wallClock = TimeInterval((time.hour ?? 0) * 3600 + (time.minute ?? 0) * 60 + (time.second ?? 0))
            + TimeInterval(time.nanosecond ?? 0) / 1e9
        var text = ""
        for _ in 0..<3 {
            let formatter = dateTimeFormatter(locale: locale, calendar: fixed, relative: true)
            let realNow = clock()
            let standIn = fixed.startOfDay(for: realNow).addingTimeInterval(wallClock - 86400)
            text = formatter.string(from: standIn)
            if fixed.isDate(clock(), inSameDayAs: realNow) { break }
        }
        return text
    }

    /// Medium date and short time, as Finder shows them; `relative` turns on "Today"/"Yesterday", capitalised as the
    /// label's first word ("Ayer", not "ayer").
    private static func dateTimeFormatter(locale: Locale, calendar: Calendar, relative: Bool) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = relative
        formatter.formattingContext = .beginningOfSentence
        return formatter
    }

    /// The full date and time, for the tooltip and the accessibility value.
    public static func detail(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return date.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: locale, calendar: calendar, timeZone: timeZone))
    }
}
