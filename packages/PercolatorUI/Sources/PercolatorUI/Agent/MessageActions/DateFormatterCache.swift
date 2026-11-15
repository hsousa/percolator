import Foundation
import Synchronization

/// `MessageTimestamp`'s medium date + short time formatters, one per locale, zone and style (#639): building a
/// `DateFormatter` costs far more than formatting with one, and the toolbar label re-renders on every row pass. Bounded:
/// past `limit` it starts over (live keys are one locale and zone plus a fixed-offset zone or two for "yesterday"; the
/// bound is a backstop). Starts over too when the system zone or locale changes: the environment passes the
/// autoupdating values, which compare equal across the change. Formatting happens under the lock, so no formatter
/// crosses threads.
final class DateFormatterCache: Sendable {
    static let shared = DateFormatterCache()

    private struct Key: Hashable {
        let locale: Locale
        let timeZone: TimeZone
        let relative: Bool
    }

    private struct State: ~Copyable {
        var formatters: [Key: DateFormatter] = [:]
        var created = 0
        var observers: [any NSObjectProtocol] = []
    }

    private let limit: Int
    private let center: NotificationCenter
    private let state = Mutex(State())

    init(limit: Int = 16, center: NotificationCenter = .default) {
        self.limit = limit
        self.center = center
        state.withLock { state in
            for name in [Notification.Name.NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification] {
                state.observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.state.withLock { $0.formatters.removeAll() }
                })
            }
        }
    }

    deinit {
        state.withLock { state in
            for observer in state.observers { center.removeObserver(observer) }
        }
    }

    /// Formatters built so far; the test seam for "once per locale, zone and style".
    var created: Int { state.withLock { $0.created } }
    var count: Int { state.withLock { $0.formatters.count } }

    /// `date` in medium date and short time, as Finder shows them; `relative` turns on "Today"/"Yesterday", capitalised
    /// as the label's first word ("Ayer", not "ayer"). `calendar` is the gregorian calendar in the label's zone.
    func string(from date: Date, locale: Locale, calendar: Calendar, relative: Bool) -> String {
        let key = Key(locale: locale, timeZone: calendar.timeZone, relative: relative)
        return state.withLock { state in
            if let formatter = state.formatters[key] { return formatter.string(from: date) }
            if state.formatters.count >= limit { state.formatters.removeAll(keepingCapacity: true) }
            state.created += 1
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = relative
            formatter.formattingContext = .beginningOfSentence
            state.formatters[key] = formatter
            return formatter.string(from: date)
        }
    }
}
