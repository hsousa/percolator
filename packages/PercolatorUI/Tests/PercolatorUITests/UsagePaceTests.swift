import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #826: the usage popovers' pace summary. A window's pace is a straight line from its start through the figure as
/// recorded (`updatedAt`); the headline speaks for the weekly windows only, the 5-hour one gets a row hint.
/// Which pace counts as behind (#1050) is `UsagePaceLevelTests`.
@Suite(.timeLimit(.minutes(1))) struct UsagePaceTests {
    /// Sunday 2026-10-25 12:50 UTC.
    static let now = StatusBarModelTests.now
    static let nnbsp = StatusBarModelTests.nnbsp
    static let day: TimeInterval = 86400
    /// A weekly window 3 days in (3/7 elapsed): it began Thu 10-22 12:50 and resets Thu 10-29 12:50.
    static let weeklyReset = now.addingTimeInterval(4 * day)

    static func weekly(_ utilization: Double, resetsAt: Date = weeklyReset, minutes: Int? = nil) -> UsageWindow {
        UsageWindow(utilization: utilization, resetsAt: resetsAt, durationMinutes: minutes)
    }

    static func pace(
        fiveHour: UsageWindow? = nil, sevenDay: UsageWindow? = nil, models: [ModelUsageWindow]? = nil, updatedAt: Date = now
    ) -> UsagePace {
        UsagePace(
            AccountUsage(fiveHour: fiveHour, sevenDay: sevenDay, updatedAt: updatedAt, modelWeekly: models),
            now: now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc)
    }

    @Test func belowPaceIsOnTrack() {
        let pace = Self.pace(sevenDay: Self.weekly(0.3))
        #expect(pace.headline == UsagePace.Headline(kind: .onTrack, text: "On track: weekly usage is on pace.", level: .normal))
        #expect(pace.sevenDay?.isAtRisk != true)
    }

    @Test func aheadOfPaceSaysWhenAndHowManyDaysEarly() {
        // 60% in 3 days runs out at 5 days: Tue 10-27 12:50, 2 days before the reset.
        let pace = Self.pace(sevenDay: Self.weekly(0.6, minutes: 10_080))
        #expect(pace.headline == UsagePace.Headline(
            kind: .atRisk,
            text: "At this pace you'll hit the weekly limit around Tue 12:50\(Self.nnbsp)PM, 2 days before it resets.",
            level: .critical))
        #expect(pace.sevenDay?.isAtRisk == true)
    }

    @Test func underADayEarlySaysHours() {
        // 88% in 6 days runs out 19 hr 38 min from now: Mon 10-26 8:28, 4 hr before the reset.
        let pace = Self.pace(sevenDay: Self.weekly(0.88, resetsAt: Self.now.addingTimeInterval(Self.day)))
        #expect(pace.headline?.text == "At this pace you'll hit the weekly limit around Mon 8:28\(Self.nnbsp)AM, 4 hr before it resets.")
    }

    @Test func oneDayEarlyIsSingular() {
        // 50% in 3 days runs out at 6 days: Wed 10-28 12:50, 1 day before the reset.
        #expect(Self.pace(sevenDay: Self.weekly(0.5)).headline?.text
            == "At this pace you'll hit the weekly limit around Wed 12:50\(Self.nnbsp)PM, 1 day before it resets.")
    }

    @Test func aFullWindowIsReached() {
        let pace = Self.pace(sevenDay: Self.weekly(1))
        #expect(pace.headline == UsagePace.Headline(
            kind: .reached, text: "Weekly limit reached. Resets Thu 12:50\(Self.nnbsp)PM.", level: .critical))
        #expect(pace.sevenDay?.isAtRisk != true, "a reached window's bar already says it")
    }

    @Test func theWorstWeeklyWindowSpeaksAndNamesItsModel() {
        let pace = Self.pace(sevenDay: Self.weekly(0.5), models: [
            ModelUsageWindow(name: "Sonnet", window: Self.weekly(0.2)),
            ModelUsageWindow(name: "Opus", window: Self.weekly(0.6)),
        ])
        #expect(pace.headline?.text == "At this pace you'll hit the Opus weekly limit around Tue 12:50\(Self.nnbsp)PM, 2 days before it resets.")
        #expect(pace.modelWeekly.map { $0?.isAtRisk } == [false, true])
        #expect(pace.sevenDay?.isAtRisk == true, "every at-risk row gets its hint")
    }

    @Test func aReachedWindowBeatsAnAtRiskOne() {
        let pace = Self.pace(sevenDay: Self.weekly(0.6), models: [ModelUsageWindow(name: "Opus", window: Self.weekly(1))])
        #expect(pace.headline?.kind == .reached)
        #expect(pace.headline?.text == "Opus weekly limit reached. Resets Thu 12:50\(Self.nnbsp)PM.")
    }

    @Test func theFiveHourWindowGetsAHintButNeverTheHeadline() {
        // 4 hours into 5, 90% used: runs out at 4 hr 27 min.
        let fiveHour = UsageWindow(utilization: 0.9, resetsAt: Self.now.addingTimeInterval(3600), durationMinutes: 300)
        let pace = Self.pace(fiveHour: fiveHour, sevenDay: Self.weekly(0.3))
        #expect(pace.fiveHour?.isAtRisk == true)
        #expect(pace.headline?.kind == .onTrack)
        #expect(Self.pace(fiveHour: fiveHour).headline == nil, "no weekly window: no headline")
    }

    @Test func underTheFloorIsOnTrack() {
        // Half a day into the week (7%): 19% would project far past the limit, but it's too little to tell.
        let pace = Self.pace(sevenDay: Self.weekly(0.19, resetsAt: Self.now.addingTimeInterval(6.5 * Self.day)))
        #expect(pace.headline?.kind == .onTrack)
        #expect(pace.sevenDay?.isAtRisk != true)
    }

    @Test func figuresOlderThanTwoHoursSayNothing() {
        let stale = Self.pace(sevenDay: Self.weekly(0.6), updatedAt: Self.now.addingTimeInterval(-UsagePace.maxAge - 1))
        #expect(stale.headline == nil)
        #expect(stale.sevenDay == nil)
        #expect(Self.pace(sevenDay: Self.weekly(0.6), updatedAt: Self.now.addingTimeInterval(-UsagePace.maxAge)).headline?.kind == .atRisk)
    }

    @Test func theProjectionRunsFromWhenTheFigureWasRecorded() {
        // 43% two hours before now (70 hr in) is behind pace and runs out at 162.8 hr; read as of now (72 hr) it
        // would be on pace.
        let pace = Self.pace(sevenDay: Self.weekly(0.43), updatedAt: Self.now.addingTimeInterval(-2 * 3600))
        #expect(pace.headline?.kind == .atRisk)
        #expect(pace.headline?.text.hasSuffix(", 5 hr before it resets.") == true)
    }

    @Test func aWindowPastItsResetOrWithoutOneSaysNothing() {
        #expect(Self.pace(sevenDay: Self.weekly(0.9, resetsAt: Self.now.addingTimeInterval(-60))).headline == nil)
        #expect(Self.pace(sevenDay: UsageWindow(utilization: 0.9)).headline == nil)
    }

    @Test func aReachedWindowWithoutAResetTimeSaysSo() {
        #expect(Self.pace(sevenDay: UsageWindow(utilization: 1)).headline?.text == "Weekly limit reached.")
    }

    @Test func aCriticalWindowOutranksAnEarlierWarning() {
        // Sonnet runs out sooner but only slightly behind; Opus (a day in, 30%) is further behind.
        let late = Self.weekly(0.865, resetsAt: Self.now.addingTimeInterval(Self.day))
        let early = Self.weekly(0.3, resetsAt: Self.now.addingTimeInterval(6 * Self.day))
        let pace = Self.pace(models: [ModelUsageWindow(name: "Sonnet", window: late), ModelUsageWindow(name: "Opus", window: early)])
        #expect(pace.headline?.level == .critical)
        #expect(pace.headline?.text.contains("Opus") == true)
    }

    @Test func aWindowFullEarlyInItsWeekIsStillReached() {
        // Half a day in: never too early to say it's used up.
        let opus = ModelUsageWindow(name: "Opus", window: Self.weekly(1, resetsAt: Self.now.addingTimeInterval(6.5 * Self.day)))
        let pace = Self.pace(sevenDay: Self.weekly(0.3), models: [opus])
        #expect(pace.headline?.text == "Opus weekly limit reached. Resets Sun 12:50\(Self.nnbsp)AM.")
    }

    @Test func modelWindowsProjectFromTheirOwnRecordTime() {
        // Opus 43% recorded two hours before the weekly windows (70 hr in) is behind pace; read as of the newer
        // `updatedAt` (72 hr) it would be on pace.
        let opus = ModelUsageWindow(name: "Opus", window: Self.weekly(0.43))
        let usage = AccountUsage(
            sevenDay: Self.weekly(0.3), updatedAt: Self.now, modelWeekly: [opus],
            modelWeeklyUpdatedAt: Self.now.addingTimeInterval(-2 * 3600))
        let pace = UsagePace(usage, now: Self.now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc)
        #expect(pace.modelWeekly.map { $0?.isAtRisk } == [true])
        #expect(pace.headline?.kind == .atRisk)
        let stale = AccountUsage(
            sevenDay: Self.weekly(0.3), updatedAt: Self.now, modelWeekly: [ModelUsageWindow(name: "Opus", window: Self.weekly(0.9))],
            modelWeeklyUpdatedAt: Self.now.addingTimeInterval(-UsagePace.maxAge - 1))
        let stalePace = UsagePace(stale, now: Self.now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc)
        #expect(stalePace.modelWeekly == [nil], "a per-model figure past maxAge says nothing")
        #expect(stalePace.headline?.kind == .onTrack, "the fresh weekly window still speaks")
    }

    @Test func earlinessUnderAnHourSaysMinutes() {
        #expect(UsagePace.earliness(25 * 60 + 10) == "25 min")
        #expect(UsagePace.earliness(5) == "1 min")
        #expect(UsagePace.earliness(2 * Self.day - 0.001) == "2 days", "rounded to the minute before flooring")
    }

    @Test func noUsageSaysNothing() {
        let pace = UsagePace(nil, now: Self.now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc)
        #expect(pace == UsagePace.none)
    }

    @Test func theModelsWindowRowsCarryTheHint() {
        let usage = AccountUsage(
            sevenDay: Self.weekly(0.6), updatedAt: Self.now, modelWeekly: [ModelUsageWindow(name: "Opus", window: Self.weekly(0.2))])
        let model = StatusBarModelTests.model(usage: usage)
        #expect(model.sevenDay?.atRisk == true)
        #expect(model.pace.headline?.kind == .atRisk)
        #expect(model.sevenDay?.accessibilityLabel.hasPrefix("Weekly limit, at risk, 60%") == true)
        #expect(model.modelWeekly.map(\.title) == ["Opus"], "the session popover shows the rows its headline may name")
        #expect(model.modelWeekly.map(\.atRisk) == [false])
        #expect(StatusBarModelTests.model(usage: AccountUsage(updatedAt: Self.now, modelWeekly: [ModelUsageWindow(name: "Opus", window: Self.weekly(0.2))]))
            .hasWindows, "a per-model window alone is a window")
        let rows = FooterAccounts.rows(
            accounts: [], usage: [Account.defaultID: usage], providers: [FooterModelTests.claude],
            now: Self.now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc)
        #expect(rows.first?.sevenDay?.atRisk == true)
        #expect(rows.first?.modelWeekly.map(\.atRisk) == [false])
        #expect(rows.first?.pace.headline?.kind == .atRisk)
    }
}
