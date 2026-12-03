import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1071: the toolbar row's ladder and live status. Context windows of 200k. The 5-hour window is half way through: 70%
/// warns, 90% is critical (`StatusBarLimitChipTests`).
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
        #expect(ComposerToolbarLadder.allCases == [.full, .glyphSettings, .ringOnly, .limitFigure])
        let flags: [(ComposerToolbarLadder) -> Bool] = [\.compactsSettings, \.hidesContextFigure, \.limitFigureOnly]
        for step in ComposerToolbarLadder.allCases {
            // Step n turns on exactly the first n flags.
            #expect(flags.map { $0(step) } == flags.indices.map { $0 < step.rawValue })
        }
    }

    // MARK: Gauge

    @Test func theGaugeIsTheRingAndUsedOverWindow() {
        let status = Self.status()
        #expect(status.showsGauge)
        #expect(status.figure == "68k / 200k")
        #expect(status.spoken == "68k of 200k used, 34%")
    }

    @Test func beforeTheFirstReplyTheFigureIsADash() {
        let status = Self.status(Self.model(used: nil))
        #expect(status.showsGauge && status.figure == "—")
    }

    /// No warning of any kind on the gauge: high context reads the same way, just a fuller ring.
    @Test func highContextAddsNoWarning() {
        #expect(Self.status(Self.model(used: 168_000)).figure == "168k / 200k")
        #expect(Self.status(Self.model(used: 192_000)).figure == "192k / 200k")
    }

    @Test func aWarningPlanLimitShowsNothingInTheRow() {
        let status = Self.status(Self.model(fiveHour: 0.7))
        #expect(status.limitChip == nil)
        #expect(status.spoken == "68k of 200k used, 34%")
    }

    @Test func aCriticalPlanLimitKeepsItsOwnChip() {
        #expect(Self.status(Self.model(fiveHour: 0.9)).limitChip?.level == .critical)
        #expect(Self.status(Self.model(limitActive: true)).limitChip?.text.hasPrefix("Limit until") == true)
    }

    @Test func aProviderWithoutUsageShowsNoGauge() {
        let codex = ProviderInfo(id: ProviderID(rawValue: "codex"), displayName: "Codex", available: true, usageWindows: false)
        let status = Self.status(Self.model(used: 192_000, fiveHour: 0.9, provider: codex))
        #expect(!status.showsGauge && status.limitChip == nil)
    }

    // MARK: Narrow steps

    @Test func theNarrowestStepKeepsTheRingAlone() {
        let ring = Self.status(step: .ringOnly)
        #expect(ring.showsGauge && ring.figure == nil)
        #expect(Self.status(Self.model(limitActive: true), step: .ringOnly).limitChip != nil, "a limit in force never drops")
    }

    /// A folded foldable's cover screen leaves the row too little for "5-hour 90%": the last step keeps the figure.
    @Test func theLastStepShowsTheLimitFigureAlone() {
        #expect(Self.status(Self.model(fiveHour: 0.9), step: .ringOnly).limitText == "5-hour 90%")
        #expect(Self.status(Self.model(fiveHour: 0.9), step: .limitFigure).limitText == "90%")
        let inForce = Self.status(Self.model(limitActive: true), step: .limitFigure)
        #expect(inForce.limitText == inForce.limitChip?.text, "a limit in force keeps its text")
    }

    // MARK: Tasks

    /// #926 (#849's narrow ladder): the badge is the only way to the tasks in the row, so no width hides it (an iPhone's
    /// row sits at a narrow step).
    @Test func theTasksBadgeCountsRunningTasksAtEveryStep() {
        #expect(Self.status(tasks: 0).tasksBadge == nil, "nothing running: no badge")
        for step in ComposerToolbarLadder.allCases { #expect(Self.status(tasks: 2, step: step).tasksBadge == 2, "\(step)") }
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
