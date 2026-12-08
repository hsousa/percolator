import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1050: a usage window's colour says how it fares against the time in it, never how full it is. Headroom is the
/// remaining quota over the remaining time.
@Suite(.timeLimit(.minutes(1))) struct UsagePaceLevelTests {
    static let now = StatusBarModelTests.now

    /// A window `elapsed` of the way through as of `now`.
    static func window(_ used: Double, elapsed: Double, minutes: Int) -> UsageWindow {
        let length = Double(minutes) * 60
        return UsageWindow(utilization: used, resetsAt: now.addingTimeInterval(length * (1 - elapsed)), durationMinutes: minutes)
    }

    static func model(
        fiveHour: UsageWindow? = nil, sevenDay: UsageWindow? = nil, models: [ModelUsageWindow]? = nil, updatedAt: Date = now
    ) -> StatusBarModel {
        StatusBarModelTests.model(usage: AccountUsage(fiveHour: fiveHour, sevenDay: sevenDay, updatedAt: updatedAt, modelWeekly: models))
    }

    @Test(arguments: [
        (0.90, 0.80, StatusBarModel.Level.critical),
        (0.90, 0.95, .normal),
        (0.50, 0.456, .warning),  // runs out 15 hr early
        (0.51, 0.50, .warning),
        (0.505, 0.50, .normal),  // headroom exactly 0.99
        (0.55, 0.50, .critical),  // headroom exactly 0.90
        (0.95, 0.947, .warning),
        (0.40, 0.10, .critical),
        (0.60, 0.10, .critical),
        (0.19, 0.0, .normal),  // under the floor
        (0.20, 0.01, .critical),
        (0.99, 0.999, .normal),
        (1.0, 0.999, .critical),
    ])
    func weekly(used: Double, elapsed: Double, level: StatusBarModel.Level) {
        let window = Self.window(used, elapsed: elapsed, minutes: 10_080)
        #expect(Self.model(sevenDay: window).sevenDay?.level == level)
        let models = [ModelUsageWindow(name: "Opus", window: window)]
        #expect(Self.model(models: models).modelWeekly.first?.level == level)
    }

    @Test(arguments: [
        (0.60, 0.40, StatusBarModel.Level.warning),
        (0.80, 0.40, .critical),
        (0.90, 0.80, .warning),
        (0.55, 0.40, .normal),  // headroom exactly 0.75
        (0.88, 0.70, .critical),  // headroom exactly 0.40
        (0.49, 0.0, .normal),  // under the floor
        (0.90, 0.95, .normal),
    ])
    func fiveHour(used: Double, elapsed: Double, level: StatusBarModel.Level) {
        #expect(Self.model(fiveHour: Self.window(used, elapsed: elapsed, minutes: 300)).fiveHour?.level == level)
    }

    /// At the very start there is no pace to project from.
    @Test func aFigureRecordedAsTheWindowBeganIsNeutral() {
        #expect(Self.model(sevenDay: Self.window(0.2, elapsed: 0, minutes: 10_080)).limitChip == nil)
    }

    @Test func aDayLongWindowUsesTheShortRules() {
        #expect(Self.model(fiveHour: Self.window(0.45, elapsed: 0.3, minutes: 1440)).fiveHour?.level == .normal)
        #expect(Self.model(fiveHour: Self.window(0.45, elapsed: 0.3, minutes: 1441)).fiveHour?.level == .critical)
    }

    @Test func unknownPaceIsNeutralUnlessUsedUp() {
        #expect(Self.model(sevenDay: UsageWindow(utilization: 0.99)).sevenDay?.level == .normal)
        #expect(Self.model(sevenDay: UsageWindow(utilization: 1)).sevenDay?.level == .critical)
        let old = Self.now.addingTimeInterval(-UsagePace.maxAge - 1)
        let ahead = Self.window(0.9, elapsed: 0.5, minutes: 10_080)
        #expect(Self.model(sevenDay: ahead, updatedAt: old).sevenDay?.level == .normal)
        let full = Self.window(1, elapsed: 0.5, minutes: 10_080)
        #expect(Self.model(sevenDay: full, updatedAt: old).sevenDay?.level == .critical)
    }

    @Test func theChipNamesTheWorstWindowAndItsShortfall() {
        // 90% at 80%: runs out at 88.9% of the week, 18 hr 40 min early.
        let weekly = Self.window(0.90, elapsed: 0.80, minutes: 10_080)
        let chip = Self.model(sevenDay: weekly).limitChip
        #expect(chip?.text == "Weekly 90% · 18 hr short")
        #expect(chip?.level == .critical)
        #expect(chip?.spoken == "Weekly limit, 90%, 18 hr short, critical")
        // A fuller window on pace never speaks.
        #expect(Self.model(sevenDay: Self.window(0.97, elapsed: 0.99, minutes: 10_080)).limitChip == nil)
        // Red beats orange however full the orange one is.
        let both = Self.model(fiveHour: Self.window(0.80, elapsed: 0.40, minutes: 300), sevenDay: Self.window(0.95, elapsed: 0.947, minutes: 10_080))
        #expect(both.limitChip?.text.hasPrefix("5-hour 80%") == true)
    }

    @Test func aUsedUpWindowsChipHasNoShortfall() {
        let chip = Self.model(sevenDay: Self.window(1, elapsed: 0.5, minutes: 10_080)).limitChip
        #expect(chip?.text == "Weekly 100%")
        #expect(chip?.level == .critical)
    }
}
