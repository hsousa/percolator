import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The plan-limit chip (#936): a window at 80 %+, or a limit in force.
@Suite(.timeLimit(.minutes(1))) struct StatusBarLimitChipTests {
    static let now = StatusBarModelTests.now
    static let later = now.addingTimeInterval(3600)

    static func chip(
        fiveHour: Double? = nil, sevenDay: Double? = nil, models: [(String, Double)] = [], pastReset: Bool = false,
        limitActive: Bool = false, limitResetsAt: Date? = nil, now: Date = now, provider: ProviderInfo? = nil
    ) -> StatusBarModel.LimitChip? {
        let reset = pastReset ? now.addingTimeInterval(-60) : later
        let usage = AccountUsage(
            fiveHour: fiveHour.map { UsageWindow(utilization: $0, resetsAt: reset, durationMinutes: 300) },
            sevenDay: sevenDay.map { UsageWindow(utilization: $0, resetsAt: reset, durationMinutes: 10_080) },
            updatedAt: now, plan: nil,
            modelWeekly: models.isEmpty ? nil : models.map { ModelUsageWindow(name: $0.0, window: UsageWindow(utilization: $0.1, resetsAt: reset)) })
        return StatusBarModel(
            StatusBarModel.Input(
                agent: StatusBarModelTests.agent(), projectDefaults: nil, catalog: StatusBarModelTests.catalog, usage: usage,
                accountName: "Personal", limitActive: limitActive, provider: provider, limitResetsAt: limitResetsAt),
            now: now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc).limitChip
    }

    @Test func absentBelowEighty() {
        #expect(Self.chip(fiveHour: 0.79, sevenDay: 0.5, models: [("Opus", 0.1)]) == nil)
        #expect(Self.chip() == nil)
    }

    @Test func warningAndCriticalAtTheBoundaries() {
        #expect(Self.chip(fiveHour: 0.80)?.level == .warning)
        #expect(Self.chip(fiveHour: 0.94)?.level == .warning)
        #expect(Self.chip(fiveHour: 0.95)?.level == .critical)
        #expect(Self.chip(fiveHour: 0.91)?.text == "5-hour 91%")
    }

    @Test func aWindowPastItsResetShowsNoChip() {
        #expect(Self.chip(fiveHour: 0.99, pastReset: true) == nil)
    }

    @Test func theHighestQualifyingWindowIsNamed() {
        #expect(Self.chip(fiveHour: 0.82, sevenDay: 0.9)?.text == "Weekly 90%")
        #expect(Self.chip(fiveHour: 0.82, sevenDay: 0.85, models: [("Opus", 0.97)])?.text == "Opus 97%")
        #expect(Self.chip(fiveHour: 0.82, sevenDay: 0.85, models: [("Opus", 0.97)])?.level == .critical)
    }

    @Test func aLimitInForceShowsItsEndAsCritical() {
        let chip = Self.chip(limitActive: true, limitResetsAt: Self.now.addingTimeInterval(5400))
        #expect(chip?.text == "Limit until 2:20\(StatusBarModelTests.nnbsp)PM")
        #expect(chip?.level == .critical)
        #expect(Self.chip(fiveHour: 0.85, limitActive: true, limitResetsAt: Self.later)?.text.hasPrefix("Limit until") == true)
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
        #expect(Self.chip(fiveHour: 0.91)?.spoken == "5-hour limit, 91%, warning")
        #expect(Self.chip(fiveHour: 0.97)?.spoken == "5-hour limit, 97%, critical")
    }
}
