import Foundation
import PercolatorProtocol

/// The host's away settings (#1127, `push.awayAfterMinutes`, `push.lockCountsAsAway`) as both apps show them: the
/// minute choices and the words. Pure.
public enum PushAwayPresentation {
    /// The minutes offered; a configured value outside them is offered too (`choices(current:)`).
    public static let minuteChoices = [1, 2, 5, 10, 15, 30, 60]

    /// `minuteChoices` plus `current` when it's another value in range, sorted.
    public static func choices(current: Int?) -> [Int] {
        guard let current, PushAwayRules.minutesRange.contains(current), !minuteChoices.contains(current) else { return minuteChoices }
        return (minuteChoices + [current]).sorted()
    }

    public static func minutesTitle(_ minutes: Int, locale: Locale = .current) -> String {
        minutes == 1
            ? String(localized: "1 minute", bundle: #bundle, locale: locale)
            : String(localized: "\(minutes) minutes", bundle: #bundle, locale: locale)
    }

    public static func awayAfterTitle(locale: Locale = .current) -> String {
        String(localized: "Push after you're away for", bundle: #bundle, locale: locale)
    }

    public static func lockTitle(locale: Locale = .current) -> String {
        String(localized: "Locked screen means away", bundle: #bundle, locale: locale)
    }

    public static func footer(locale: Locale = .current) -> String {
        String(
            localized: """
                Phones get pushes only while you're away from every Mac connected to this host: no input for this long, \
                or its notifications are off. With a locked screen, approvals and questions push at once. Using your \
                phone counts as away until a Mac sees input again.
                """,
            bundle: #bundle, locale: locale)
    }
}
