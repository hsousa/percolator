import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The plan-limit chip (#936): a window behind its pace or used up (#1050), or a limit in force. Every window here is
/// half way through: the 5-hour one warns above 62.5% and is critical from 80%, a weekly one above 50.5% and from 55%.
@Suite(.timeLimit(.minutes(1))) struct StatusBarLimitChipTests {
    static let now = StatusBarModelTests.now
    static let later = now.addingTimeInterval(3600)

    static func chip(
        fiveHour: Double? = nil, sevenDay: Double? = nil, models: [(String, Double)] = [], pastReset: Bool = false,
        limitActive: Bool = false, limitResetsAt: Date? = nil, now: Date = now, provider: ProviderInfo? = nil
    ) -> StatusBarModel.LimitChip? {
        func reset(_ length: TimeInterval) -> Date { now.addingTimeInterval(pastReset ? -60 : length / 2) }
        let week = reset(7 * 86400)
        let usage = AccountUsage(
            fiveHour: fiveHour.map { UsageWindow(utilization: $0, resetsAt: reset(5 * 3600), durationMinutes: 300) },
            sevenDay: sevenDay.map { UsageWindow(utilization: $0, resetsAt: week, durationMinutes: 10_080) },
            updatedAt: now, plan: nil,
            modelWeekly: models.isEmpty ? nil : models.map { ModelUsageWindow(name: $0.0, window: UsageWindow(utilization: $0.1, resetsAt: week)) })
        return StatusBarModel(
            StatusBarModel.Input(
                agent: StatusBarModelTests.agent(), projectDefaults: nil, catalog: StatusBarModelTests.catalog, usage: usage,
                accountName: "Personal", limitActive: limitActive, provider: provider, limitResetsAt: limitResetsAt),
            now: now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc).limitChip
    }

    @Test func absentOnPace() {
        #expect(Self.chip(fiveHour: 0.62, sevenDay: 0.5, models: [("Opus", 0.1)]) == nil)
        #expect(Self.chip() == nil)
    }

    @Test func warningAndCriticalBehindPace() {
        #expect(Self.chip(fiveHour: 0.63)?.level == .warning)
        #expect(Self.chip(fiveHour: 0.79)?.level == .warning)
        #expect(Self.chip(fiveHour: 0.80)?.level == .critical)
        #expect(Self.chip(fiveHour: 0.70)?.text == "5-hour 70% · 1 hr short")
        #expect(Self.chip(fiveHour: 0.70)?.shortText == "5-hour 70%")
    }

    @Test func aWindowPastItsResetShowsNoChip() {
        #expect(Self.chip(fiveHour: 0.99, pastReset: true) == nil)
    }

    @Test func theWorstWindowIsNamed() {
        #expect(Self.chip(fiveHour: 0.66, sevenDay: 0.7)?.shortText == "Weekly 70%")
        #expect(Self.chip(fiveHour: 0.66, sevenDay: 0.7, models: [("Opus", 0.9)])?.shortText == "Opus 90%")
        #expect(Self.chip(fiveHour: 0.66, sevenDay: 0.7, models: [("Opus", 0.9)])?.level == .critical)
    }

    @Test func aLimitInForceShowsItsEndAsCritical() {
        let chip = Self.chip(limitActive: true, limitResetsAt: Self.now.addingTimeInterval(5400))
        #expect(chip?.text == "Limit until 2:20\(StatusBarModelTests.nnbsp)PM")
        #expect(chip?.level == .critical)
        #expect(Self.chip(fiveHour: 0.7, limitActive: true, limitResetsAt: Self.later)?.text.hasPrefix("Limit until") == true)
        #expect(Self.chip(limitActive: true)?.text == "Limit reached", "no reset time known")
    }

    @Test func aResetThatPassesHidesTheLimitChip() {
        let reset = Self.now.addingTimeInterval(60)
        #expect(Self.chip(limitActive: true, limitResetsAt: reset) != nil)
        #expect(Self.chip(limitActive: true, limitResetsAt: reset, now: reset) == nil, "exactly at the reset counts as over")
        #expect(Self.chip(limitActive: true, limitResetsAt: reset, now: reset.addingTimeInterval(1)) == nil)
    }

    @Test func hiddenWithoutUsageWindows() {
        let provider = ProviderInfo(id: "codex", displayName: "Codex", available: true, usageWindows: false)
        #expect(Self.chip(fiveHour: 0.99, provider: provider) == nil)
    }

    @Test func spokenNamesTheLevel() {
        #expect(Self.chip(fiveHour: 0.70)?.spoken == "5-hour limit, 70%, 1 hr short, warning")
        #expect(Self.chip(fiveHour: 1)?.spoken == "5-hour limit, 100%, critical")
    }
}
