import Foundation
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct PushAwayPresentationTests {
    @Test func offersTheStandardMinutesAndTheDefault() {
        #expect(PushAwayPresentation.minuteChoices.contains(2))
        #expect(PushAwayPresentation.choices(current: nil) == PushAwayPresentation.minuteChoices)
        #expect(PushAwayPresentation.choices(current: 5) == PushAwayPresentation.minuteChoices)
    }

    @Test func aConfiguredOddValueIsOfferedInOrder() {
        #expect(PushAwayPresentation.choices(current: 7) == [1, 2, 5, 7, 10, 15, 30, 60])
        #expect(PushAwayPresentation.choices(current: 0) == PushAwayPresentation.minuteChoices, "out of range: never offered")
        #expect(PushAwayPresentation.choices(current: 90) == PushAwayPresentation.minuteChoices)
    }

    @Test func minuteTitles() {
        let locale = Locale(identifier: "en")
        #expect(PushAwayPresentation.minutesTitle(1, locale: locale) == "1 minute")
        #expect(PushAwayPresentation.minutesTitle(15, locale: locale) == "15 minutes")
        #expect(!PushAwayPresentation.footer(locale: locale).isEmpty)
        #expect(PushAwayPresentation.awayAfterTitle(locale: locale) == "Push after you're away for")
        #expect(PushAwayPresentation.lockTitle(locale: locale) == "Locked screen means away")
    }
}
