import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1071: the toolbar row's ladder and live status. Context windows of 200k: 68k normal, 168k (84%) warning, 192k
/// (96%) critical. The 5-hour window is half way through: 70% warns, 90% is critical (`StatusBarLimitChipTests`).
@Suite(.timeLimit(.minutes(1))) struct ComposerToolbarRulesTests {
    static let now = StatusBarModelTests.now

    static func model(
        used: Int? = 68_000, fiveHour: Double? = nil, limitActive: Bool = false, provider: ProviderInfo? = nil
    ) -> StatusBarModel {
        let usage = fiveHour.map {
            AccountUsage(
                fiveHour: UsageWindow(utilization: $0, resetsAt: now.addingTimeInterval(2.5 * 3600), durationMinutes: 300),
                sevenDay: nil, updatedAt: now, plan: nil)
        }
        return StatusBarModel(
            StatusBarModel.Input(
                agent: StatusBarModelTests.agent(context: used.map { ContextUsage(usedTokens: $0, windowTokens: 200_000) }),
                projectDefaults: nil, catalog: StatusBarModelTests.catalog, usage: usage, accountName: "Personal",
                limitActive: limitActive, provider: provider, limitResetsAt: limitActive ? now.addingTimeInterval(1800) : nil),
            now: now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc)
    }

    static func status(_ model: StatusBarModel = model(), tasks: Int = 0, step: ComposerToolbarLadder = .full) -> LiveStatus {
        LiveStatus(model, runningTasks: tasks, step: step)
    }

    // MARK: Ladder

    @Test func theLadderStepsAccumulateInOrder() {
        #expect(ComposerToolbarLadder.allCases == [.full, .glyphSettings, .hidesTasks, .hidesRing])
        let flags: [(ComposerToolbarLadder) -> Bool] = [\.compactsSettings, \.hidesTasksCount, \.hidesNormalRing]
        for step in ComposerToolbarLadder.allCases {
            // Step n turns on exactly the first n flags.
            #expect(flags.map { $0(step) } == flags.indices.map { $0 < step.rawValue })
        }
    }

    // MARK: Gauge

    @Test func atRestOnlyTheRingShows() {
        let status = Self.status()
        #expect(status.showsGauge && status.showsRing)
        #expect(status.figure == nil)
        #expect(!status.showsCompact)
        #expect(status.level == .normal)
        #expect(status.spoken == "68k of 200k used, 34%")
    }

    @Test func beforeTheFirstReplyTheRingShowsEmpty() {
        let status = Self.status(Self.model(used: nil))
        #expect(status.showsGauge && status.showsRing && status.figure == nil)
    }

    @Test func warningAddsTheFigureAndCriticalAlsoCompact() {
        let warning = Self.status(Self.model(used: 168_000))
        #expect(warning.figure == "84%")
        #expect(warning.level == .warning)
        #expect(!warning.showsCompact)
        let critical = Self.status(Self.model(used: 192_000))
        #expect(critical.figure == "96%")
        #expect(critical.level == .critical)
        #expect(critical.showsCompact)
    }

    @Test func aWarningPlanLimitMergesIntoTheGauge() {
        let status = Self.status(Self.model(fiveHour: 0.7))
        #expect(status.mergedLimit == "5-hour 70%")
        #expect(status.limitChip == nil, "no chip of its own")
        #expect(status.figure == nil, "context is still normal")
        #expect(status.spoken == "68k of 200k used, 34%, 5-hour limit, 70%, 1 hr short, warning")
    }

    @Test func aWarningLimitAndWarningContextShareTheItem() {
        let status = Self.status(Self.model(used: 168_000, fiveHour: 0.7))
        #expect(status.figure == "84%" && status.mergedLimit == "5-hour 70%" && status.limitChip == nil)
    }

    @Test func aCriticalPlanLimitKeepsItsOwnChip() {
        let behind = Self.status(Self.model(fiveHour: 0.9))
        #expect(behind.limitChip?.level == .critical)
        #expect(behind.mergedLimit == nil)
        let inForce = Self.status(Self.model(limitActive: true))
        #expect(inForce.limitChip?.text.hasPrefix("Limit until") == true)
        #expect(inForce.mergedLimit == nil)
    }

    @Test func aProviderWithoutUsageShowsNoGauge() {
        let codex = ProviderInfo(id: ProviderID(rawValue: "codex"), displayName: "Codex", available: true, usageWindows: false)
        let status = Self.status(Self.model(used: 192_000, fiveHour: 0.9, provider: codex))
        #expect(!status.showsGauge && status.limitChip == nil && status.mergedLimit == nil)
    }

    // MARK: Narrow steps

    @Test func theNarrowestStepHidesANormalRingOnly() {
        #expect(!Self.status(step: .hidesRing).showsGauge, "nothing left to show")
        let warning = Self.status(Self.model(used: 168_000), step: .hidesRing)
        #expect(warning.showsGauge && warning.showsRing && warning.figure == "84%", "warnings always show")
        let limit = Self.status(Self.model(fiveHour: 0.7), step: .hidesRing)
        #expect(limit.showsGauge && limit.mergedLimit == "5-hour 70%")
        #expect(!limit.showsRing, "context is normal")
        let inForce = Self.status(Self.model(limitActive: true), step: .hidesRing)
        #expect(inForce.limitChip != nil, "a limit in force never drops")
    }

    // MARK: Tasks

    @Test func theTasksBadgeCountsRunningTasksUntilItsStep() {
        #expect(Self.status(tasks: 0).tasksBadge == nil, "finished tasks: the task card has them")
        #expect(Self.status(tasks: 2).tasksBadge == 2)
        #expect(Self.status(tasks: 2, step: .glyphSettings).tasksBadge == 2)
        #expect(Self.status(tasks: 2, step: .hidesTasks).tasksBadge == nil)
    }

    // MARK: Mode glyph

    @Test func everyClaudeModeHasItsOwnGlyph() {
        let symbols = StatusBarModel.claudeModes.map { StatusBarModel.modeSymbol($0) }
        #expect(!symbols.contains(""))
        #expect(Set(symbols).count == symbols.count)
        #expect(StatusBarModel.modeSymbol("plan") == "diamond")
        #expect(StatusBarModel.modeSymbol("bypassPermissions") == "exclamationmark.triangle")
        #expect(StatusBarModel.modeSymbol("someProviderMode") == "slider.horizontal.3", "another provider's mode")
        #expect(StatusBarModel.modeSymbol(nil) == "slider.horizontal.3")
    }
}
