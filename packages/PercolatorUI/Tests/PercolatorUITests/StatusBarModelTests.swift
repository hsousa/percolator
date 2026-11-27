import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct StatusBarModelTests {
    /// Sunday 2026-10-25 12:50 UTC.
    static let now = Date(timeIntervalSince1970: 1_792_932_600)
    static let locale = Locale(identifier: "en_US_POSIX")
    /// The narrow no-break space Foundation puts before AM/PM.
    static let nnbsp = "\u{202F}"
    static let utc = TimeZone(identifier: "UTC")!
    static let agentID = AgentID(host: HostID(rawValue: "mac"), local: "a1")

    static let catalog = [
        ModelInfo(value: "default", resolvedModel: "claude-opus-5", displayName: "Default (recommended)", description: "Opus 5"),
        ModelInfo(value: "opus", resolvedModel: "claude-opus-5", displayName: "Opus", description: "Complex work"),
        ModelInfo(value: "haiku", resolvedModel: "claude-haiku-5", displayName: "Haiku", effortLevels: ["low", "medium"]),
        ModelInfo(value: "claude-sonnet-4-5", displayName: "Sonnet 4.5"),
    ]

    static func agent(
        settings: AgentSettings? = nil, effective: AgentSettings? = nil, context: ContextUsage? = nil
    ) -> Agent {
        Agent(id: agentID, conversationID: nil, previousConversationIDs: [], settings: settings, effective: effective, context: context)
    }

    static func model(
        _ agent: Agent = agent(), projectDefaults: AgentSettings? = nil, catalog: [ModelInfo] = catalog,
        usage: AccountUsage? = nil, accountName: String = "Personal", limitActive: Bool = false, now: Date = now,
        provider: ProviderInfo? = nil
    ) -> StatusBarModel {
        StatusBarModel(
            StatusBarModel.Input(
                agent: agent, projectDefaults: projectDefaults, catalog: catalog, usage: usage, accountName: accountName,
                limitActive: limitActive, provider: provider),
            now: now, locale: locale, timeZone: utc)
    }

    static func usage(
        fiveHour: UsageWindow? = nil, sevenDay: UsageWindow? = nil, updatedAt: Date = now, plan: String? = nil
    ) -> AccountUsage {
        AccountUsage(fiveHour: fiveHour, sevenDay: sevenDay, updatedAt: updatedAt, plan: plan)
    }

    // MARK: Values the bar reads itself (#630)

    @Test func readValuesReplaceTheHostsOnlyWhenGiven() {
        let stale = ContextUsage(usedTokens: 10, windowTokens: 100)
        let input = StatusBarModel.Input(
            agent: Self.agent(context: stale), projectDefaults: nil, catalog: Self.catalog, usage: nil, accountName: "Personal",
            limitActive: false, slot: SlotStatus(job: SlotJob(
                id: "xcode:1", pool: "xcode", weight: 1, state: .running, position: nil, project: "p", worktree: "/w/a",
                sessionID: nil, label: "build", command: "xcodebuild", enqueuedAt: Self.now, admittedAt: Self.now
            ), phase: .running(since: Self.now)))
        #expect(input.reading() == input, "nothing read: the host's values stand")

        let current = ContextUsage(usedTokens: 50, windowTokens: 100)
        let read = input.reading(slot: .some(nil), context: .some(current))
        #expect(read.agent.context == current, "`agent.context` is newer than the session's agent")
        #expect(read.slot == nil, "a read nil clears")
        #expect(StatusBarModel(read, now: Self.now).gaugeText == "50%")
        #expect(input.reading(context: .some(nil)).agent.context == nil)
    }

    // MARK: Labels

    @Test func labelsComeFromWhatClaudeRunsWith() {
        let model = Self.model(Self.agent(
            settings: AgentSettings(model: "haiku", effort: "low", permissionMode: "plan"),
            effective: AgentSettings(model: "opus", effort: "xhigh", permissionMode: "acceptEdits")))
        #expect(model.modelLabel == "Opus")
        #expect(model.effortLabel == "Extra high")
        #expect(model.modeLabel == "Accept edits")
    }

    @Test func aResolvedModelNameShowsItsCatalogEntryNotTheDefaultAlias() {
        let model = Self.model(Self.agent(effective: AgentSettings(model: "claude-opus-5")))
        #expect(model.modelLabel == "Opus")
    }

    @Test func anUnknownModelShowsItsRawName() {
        #expect(Self.model(Self.agent(effective: AgentSettings(model: "claude-next"))).modelLabel == "claude-next")
    }

    @Test func labelsFallBackToTheResolvedPicksThenADash() {
        let resolved = Self.model(
            Self.agent(settings: AgentSettings(effort: "max")),
            projectDefaults: AgentSettings(model: "haiku", effort: "low", permissionMode: "bypassPermissions"))
        #expect(resolved.modelLabel == "Haiku")
        #expect(resolved.effortLabel == "Max")
        #expect(resolved.modeLabel == "Bypass permissions")
        let nothing = Self.model()
        #expect(nothing.modelLabel == "—")
        #expect(nothing.effortLabel == "—")
        #expect(nothing.modeLabel == "—")
    }

    @Test func claudesDefaultModeShowsAsManual() {
        #expect(Self.model(Self.agent(effective: AgentSettings(permissionMode: "default"))).modeLabel == "Manual")
        #expect(Self.model(Self.agent(effective: AgentSettings(permissionMode: "manual"))).modeLabel == "Manual")
        #expect(Self.model(Self.agent(effective: AgentSettings(permissionMode: "auto"))).modeLabel == "Auto")
        #expect(Self.model(Self.agent(effective: AgentSettings(permissionMode: "default"))).checkedMode == "manual")
    }

    @Test func effortLabelsNameEveryLevel() {
        let labels = AgentSettings.effortLevels.map { StatusBarModel.effortLabel($0) }
        #expect(labels == ["Low", "Medium", "High", "Extra high", "Max"])
        let modes = StatusBarModel.modes.map { StatusBarModel.modeLabel($0) }
        #expect(modes == ["Manual", "Accept edits", "Plan", "Auto", "Bypass permissions"])
    }

    @Test func theDefaultAliasItemHasItsOwnID() {
        #expect(StatusBarModel.modelItemID("opus") == "status-model-opus")
        #expect(StatusBarModel.modelItemID("default") == "status-model-alias-default")
    }

    // MARK: Catalog

    @Test func anEmptyCatalogFallsBackToTheBuiltInAliases() {
        let model = Self.model(catalog: [])
        #expect(model.models.map(\.value) == ["default", "opus", "sonnet", "haiku", "fable"])
        #expect(model.models.map(\.displayName) == ["Default", "Opus", "Sonnet", "Haiku", "Fable"])
        #expect(model.otherModels.isEmpty)
        #expect(model.effortLevels == AgentSettings.effortLevels)
    }

    @Test func aliasesComeFirstAndFullNamesGoUnderOtherModels() {
        let model = Self.model()
        #expect(model.models == Self.catalog)
        #expect(model.primaryModels.map(\.value) == ["default", "opus", "haiku"])
        #expect(model.otherModels.map(\.value) == ["claude-sonnet-4-5"])
    }

    @Test func effortLevelsAreTheSelectedModelsOrAllFive() {
        #expect(Self.model(Self.agent(effective: AgentSettings(model: "haiku"))).effortLevels == ["low", "medium"])
        #expect(Self.model(Self.agent(effective: AgentSettings(model: "claude-haiku-5"))).effortLevels == ["low", "medium"])
        #expect(Self.model(Self.agent(effective: AgentSettings(model: "claude-unknown"))).effortLevels == AgentSettings.effortLevels)
        #expect(Self.model(Self.agent(effective: AgentSettings(model: "opus"))).effortLevels == AgentSettings.effortLevels)
    }

    @Test func theCheckedModelIsThePickThenWhatRuns() {
        #expect(Self.model(Self.agent(settings: AgentSettings(model: "opus"), effective: AgentSettings(model: "claude-opus-5"))).checkedModel == "opus")
        #expect(Self.model(Self.agent(effective: AgentSettings(model: "haiku"))).checkedModel == "haiku")
        // No pick: Default is what runs, even though Opus resolves to the same model.
        #expect(Self.model(Self.agent(effective: AgentSettings(model: "claude-opus-5"))).checkedModel == "default")
        // A running model the catalog can't name checks nothing (it isn't Default).
        #expect(Self.model(Self.agent(effective: AgentSettings(model: "claude-unknown"))).checkedModel == nil)
        #expect(Self.model().checkedModel == "default")
        #expect(Self.model(catalog: [ModelInfo(value: "haiku", displayName: "Haiku")]).checkedModel == nil)
    }

    // MARK: Gauge level

    @Test(arguments: [(0.79, StatusBarModel.Level.normal), (0.80, .warning), (0.94, .warning), (0.95, .critical)])
    func levelsFollowTheContextBoundaries(fraction: Double, level: StatusBarModel.Level) {
        let used = Int((fraction * 1_000_000).rounded())
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: used, windowTokens: 1_000_000))).level == level)
    }

    @Test func aPlanLimitNoLongerChangesTheGaugeLevel() {
        let usage = Self.usage(fiveHour: UsageWindow(utilization: 0.99, resetsAt: Self.now.addingTimeInterval(3600)), sevenDay: UsageWindow(utilization: 0.99))
        #expect(Self.model(usage: usage).level == .normal)
    }

    @Test func aLimitInForceNoLongerTurnsTheGaugeCritical() {
        var limited = Self.agent()
        limited.limit = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(60))
        #expect(Self.model(limited, limitActive: true).level == .normal)
        #expect(Self.model(limitActive: true).level == .normal)
    }

    @Test func theGaugeFigureIsUsedOverWindow() {
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: 68_000, windowTokens: 200_000))).gaugeFigure == "68k / 200k")
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: 68_000))).gaugeFigure == "68k")
        #expect(Self.model().gaugeFigure == "—")
    }

    @Test func theNarrowGaugeDropsTheWindow() {
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: 68_000, windowTokens: 200_000))).gaugeShortFigure == "68k")
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: 68_000))).gaugeShortFigure == "68k")
        #expect(Self.model().gaugeShortFigure == "—")
    }

    @Test func theMergedMenuNamesModelAndEffortAndKeepsTheChecks() {
        let settings = AgentSettings(model: "opus", effort: "high")
        let merged = Self.model(Self.agent(settings: settings, effective: settings))
        #expect(merged.mergedSettingsLabel == "\(merged.modelLabel) · High")
        #expect(merged.checkedModel == "opus")
        #expect(merged.checkedEffort == "high")
        #expect(merged.effortLevels.contains("high"))
    }

    @Test func theMergedLabelIsJustTheModelWithoutAnEffort() {
        let none = Self.model()
        #expect(none.mergedSettingsLabel == none.modelLabel)
    }

    @Test func theLadderStepsAccumulateInOrder() {
        #expect(StatusBarLadder.allCases == [.full, .shortGauge, .tasksCount, .mergedSettings, .queueIcon])
        let flags: [(StatusBarLadder) -> Bool] = [\.dropsGaugeWindow, \.showsTasksCountOnly, \.mergesSettings, \.showsQueueAsIcon]
        for step in StatusBarLadder.allCases {
            // Step n turns on exactly the first n flags.
            #expect(flags.map { $0(step) } == flags.indices.map { $0 < step.rawValue })
        }
    }

    @Test func theGaugeSpokenValueNamesTheLevelAtWarningAndCritical() {
        func spoken(_ used: Int) -> String {
            Self.model(Self.agent(context: ContextUsage(usedTokens: used, windowTokens: 200_000))).gaugeSpoken
        }
        #expect(spoken(68_000) == "68k of 200k used, 34%")
        #expect(spoken(160_000) == "160k of 200k used, 80%, warning")
        #expect(spoken(190_000) == "190k of 200k used, 95%, critical")
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: 68_000))).gaugeSpoken == "68k used")
        #expect(Self.model().gaugeSpoken == "No reply yet")
    }

    // MARK: Gauge and context row

    @Test func theGaugeShowsTheContextPercentOrADash() {
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: 119_000, windowTokens: 1_000_000))).gaugeText == "12%")
        #expect(Self.model().gaugeText == "—")
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: 119_000))).gaugeText == "—")
    }

    @Test func theContextDetailShowsUsedOfTheWindow() {
        let known = Self.model(Self.agent(context: ContextUsage(usedTokens: 86_000, windowTokens: 1_000_000)))
        #expect(known.contextDetail == "86k of 1M")
        #expect(known.gaugeText == "9%")
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: 45_200, windowTokens: 200_000))).contextDetail == "45k of 200k")
    }

    @Test func anUnknownWindowShowsTheTokensAndADash() {
        let model = Self.model(Self.agent(context: ContextUsage(usedTokens: 86_000)))
        #expect(model.contextDetail == "86k")
        #expect(model.gaugeText == "—")
        #expect(model.contextFraction == nil)
        #expect(model.contextLevel == .normal)
    }

    @Test func noContextYetSaysNoReplyYet() {
        let model = Self.model()
        #expect(model.contextDetail == "No reply yet")
        #expect(model.gaugeText == "—")
        #expect(model.contextFraction == nil)
    }

    @Test func tokenCountsAreCompact() {
        #expect(StatusBarModel.tokens(950) == "950")
        #expect(StatusBarModel.tokens(1_500) == "1.5k")
        #expect(StatusBarModel.tokens(119_000) == "119k")
        #expect(StatusBarModel.tokens(1_000_000) == "1M")
        #expect(StatusBarModel.tokens(1_500_000) == "1.5M")
    }

    // MARK: Windows

    @Test func theElapsedFractionIsWhereNowSitsInTheWindow() throws {
        // 5 h window, 2 h 2 m to go: 2 h 58 m elapsed.
        let usage = Self.usage(
            fiveHour: UsageWindow(utilization: 0.87, resetsAt: Self.now.addingTimeInterval(2 * 3600 + 2 * 60)),
            sevenDay: UsageWindow(utilization: 0.12, resetsAt: Self.now.addingTimeInterval(4 * 86400 + 3600 + 600)))
        let model = Self.model(usage: usage)
        let fiveHour = try #require(model.fiveHour)
        #expect(abs(try #require(fiveHour.elapsed) - (178.0 / 300.0)) < 1e-9)
        #expect(fiveHour.fraction == 0.87)
        #expect(fiveHour.percentText == "87%")
        #expect(fiveHour.resetText == "Resets in 2 hr 2 min")
        #expect(!fiveHour.isPastReset)
        let sevenDay = try #require(model.sevenDay)
        let left = 4 * 86400.0 + 3600 + 600
        #expect(abs(try #require(sevenDay.elapsed) - (7 * 86400 - left) / (7 * 86400)) < 1e-9)
        #expect(sevenDay.resetText == "Resets Thu 2:00\(Self.nnbsp)PM")
    }

    @Test func aWindowAtOrPastItsResetSaysWhenItReset() throws {
        let atReset = try #require(Self.model(usage: Self.usage(fiveHour: UsageWindow(utilization: 0.99, resetsAt: Self.now))).fiveHour)
        #expect(atReset.elapsed == 1)
        #expect(atReset.isPastReset)
        #expect(atReset.resetText == "Reset at 12:50\(Self.nnbsp)PM")
        #expect(atReset.percentText == "—")
        #expect(atReset.level == .normal)
        let past = try #require(Self.model(usage: Self.usage(sevenDay: UsageWindow(utilization: 0.4, resetsAt: Self.now.addingTimeInterval(-3600)))).sevenDay)
        #expect(past.elapsed == 1)
        #expect(past.isPastReset)
        #expect(past.resetText == "Reset at 11:50\(Self.nnbsp)AM")
        #expect(past.percentText == "—")
    }

    @Test func aWindowWithoutAResetHasNoTick() throws {
        let row = try #require(Self.model(usage: Self.usage(fiveHour: UsageWindow(utilization: 0.3))).fiveHour)
        #expect(row.elapsed == nil)
        #expect(!row.isPastReset)
        #expect(row.resetText == "")
    }

    @Test func aResetLongerThanTheWindowClampsTheTickToTheStart() throws {
        let row = try #require(Self.model(usage: Self.usage(fiveHour: UsageWindow(utilization: 0.1, resetsAt: Self.now.addingTimeInterval(6 * 3600)))).fiveHour)
        #expect(row.elapsed == 0)
    }

    func reset(in interval: TimeInterval) -> String {
        StatusBarModel.resetText(Self.now.addingTimeInterval(interval), now: Self.now, locale: Self.locale, timeZone: Self.utc)
    }

    @Test func resetTextUnderAnHourIsMinutes() {
        #expect(reset(in: 52 * 60) == "Resets in 52 min")
        // Rounded up: never "in 0 min".
        #expect(reset(in: 20) == "Resets in 1 min")
        #expect(reset(in: 59 * 60 + 1) == "Resets in 1 hr")
    }

    @Test func resetTextUnderADayIsHoursAndMinutes() {
        #expect(reset(in: 3 * 3600 + 38 * 60) == "Resets in 3 hr 38 min")
        #expect(reset(in: 3 * 3600) == "Resets in 3 hr")
        // 23 h 59 m is still relative.
        #expect(reset(in: 86_340) == "Resets in 23 hr 59 min")
    }

    @Test func resetTextADayOrMoreAwayNamesTheDayAndTime() {
        #expect(reset(in: 86_400) == "Resets Mon 12:50\(Self.nnbsp)PM")
        // Saturday 2026-10-31 05:00 UTC.
        #expect(reset(in: 6 * 86400 - 7 * 3600 - 50 * 60) == "Resets Sat 5:00\(Self.nnbsp)AM")
    }

    @Test func resetTextFollowsTheTimeZone() {
        let lisbon = TimeZone(identifier: "Europe/Lisbon")!
        // 2026-10-25 is past the end of summer time: Lisbon is UTC.
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let later = Self.now.addingTimeInterval(2 * 86400)
        #expect(StatusBarModel.resetText(later, now: Self.now, locale: Self.locale, timeZone: lisbon) == "Resets Tue 12:50\(Self.nnbsp)PM")
        #expect(StatusBarModel.resetText(later, now: Self.now, locale: Self.locale, timeZone: tokyo) == "Resets Tue 9:50\(Self.nnbsp)PM")
    }

    @Test func noUsageMeansNoWindowRows() {
        let model = Self.model()
        #expect(model.fiveHour == nil)
        #expect(model.sevenDay == nil)
        #expect(!model.hasWindows)
        // A plan alone (the startup probe's) has no windows.
        #expect(!Self.model(usage: Self.usage(plan: "Claude Pro")).hasWindows)
        #expect(Self.model(usage: Self.usage(sevenDay: UsageWindow(utilization: 0.1))).hasWindows)
    }

    // MARK: Window levels

    /// By pace (#1050, `UsagePaceLevelTests`): 80 % through the window here.
    @Test(arguments: [(0.84, StatusBarModel.Level.normal), (0.86, .warning), (0.92, .critical)])
    func aWindowsPercentTakesItsLevel(fraction: Double, level: StatusBarModel.Level) throws {
        let usage = Self.usage(fiveHour: UsageWindow(utilization: fraction, resetsAt: Self.now.addingTimeInterval(3600)))
        #expect(try #require(Self.model(usage: usage).fiveHour).level == level)
    }

    @Test(arguments: [(0.79, StatusBarModel.Level.normal), (0.80, .warning), (0.95, .critical)])
    func theContextPercentTakesItsLevel(fraction: Double, level: StatusBarModel.Level) {
        let used = Int((fraction * 200_000).rounded())
        #expect(Self.model(Self.agent(context: ContextUsage(usedTokens: used, windowTokens: 200_000))).contextLevel == level)
    }

    @Test func levelsMapToTheStatusColours() {
        #expect(StatusBarModel.Level.normal.color == nil)
        #expect(StatusBarModel.Level.warning.color == .statusWaiting)
        #expect(StatusBarModel.Level.critical.color == .statusError)
        // Text takes the readable variant at warning; the fill keeps the bright one.
        #expect(StatusBarModel.Level.normal.textColor == nil)
        #expect(StatusBarModel.Level.warning.textColor == .statusWaitingText)
        #expect(StatusBarModel.Level.critical.textColor == .statusError)
    }

    @Test func aWindowPastItsResetDrawsAnEmptyBar() throws {
        let past = try #require(Self.model(usage: Self.usage(fiveHour: UsageWindow(utilization: 0.99, resetsAt: Self.now.addingTimeInterval(-60)))).fiveHour)
        #expect(past.fraction == 0.99)
        #expect(past.barFraction == 0)
        let current = try #require(Self.model(usage: Self.usage(fiveHour: UsageWindow(utilization: 0.4, resetsAt: Self.now.addingTimeInterval(60)))).fiveHour)
        #expect(current.barFraction == 0.4)
    }

    // MARK: Accessibility

    @Test func theContextItemSpeaksItsFigures() {
        let known = Self.model(Self.agent(context: ContextUsage(usedTokens: 86_000, windowTokens: 1_000_000)))
        #expect(known.contextAccessibilityLabel == "Context, 86k of 1M, 9%")
        #expect(known.contextSpoken == "86k of 1M, 9%")
        // No dash is spoken.
        let unknown = Self.model(Self.agent(context: ContextUsage(usedTokens: 86_000)))
        #expect(unknown.contextAccessibilityLabel == "Context, 86k")
        #expect(unknown.contextSpoken == "86k")
        let none = Self.model()
        #expect(none.contextAccessibilityLabel == "Context, No reply yet")
        #expect(none.contextSpoken == "No reply yet")
    }

    @Test func aWindowRowSpeaksItsFigures() throws {
        let usage = Self.usage(
            fiveHour: UsageWindow(utilization: 0.21, resetsAt: Self.now.addingTimeInterval(2 * 3600)),
            sevenDay: UsageWindow(utilization: 0.3))
        let model = Self.model(usage: usage)
        let fiveHour = try #require(model.fiveHour)
        #expect(fiveHour.accessibilityLabel == "5-hour limit, 21%, Resets in 2 hr")
        #expect(fiveHour.spoken == "21%, Resets in 2 hr")
        // No reset time: no trailing separator.
        let sevenDay = try #require(model.sevenDay)
        #expect(sevenDay.accessibilityLabel == "Weekly limit, 30%")
        #expect(sevenDay.spoken == "30%")
    }

    @Test func aWindowPastItsResetSpeaksOnlyWhenItReset() throws {
        let past = try #require(Self.model(usage: Self.usage(sevenDay: UsageWindow(utilization: 0.4, resetsAt: Self.now.addingTimeInterval(-3600)))).sevenDay)
        #expect(past.accessibilityLabel == "Weekly limit, Reset at 11:50\(Self.nnbsp)AM")
        #expect(past.spoken == "Reset at 11:50\(Self.nnbsp)AM")
    }

    @Test func aRowWithNoFiguresSpeaksItsTitleAlone() {
        #expect(StatusBarModel.spokenLabel("Weekly limit", "") == "Weekly limit")
    }

    /// A disabled menu (a pick in flight) passes `isEnabled` to its label, which steps down a level.
    @Test func menuLabelsDimWhileDisabled() {
        #expect(StatusMenuLabel.emphasis(enabled: true) == (.primary, .secondary))
        #expect(StatusMenuLabel.emphasis(enabled: false) == (.tertiary, .quaternary))
    }

    // MARK: Limits header

    @Test func theHeaderNamesThePlanWithoutClaude() {
        #expect(Self.model(usage: Self.usage(plan: "Claude Pro")).limitsHeader == "Plan usage limits · Pro")
        #expect(Self.model(usage: Self.usage(plan: "Claude Max (5x)")).limitsHeader == "Plan usage limits · Max (5x)")
        // Only a leading "Claude " goes.
        #expect(Self.model(usage: Self.usage(plan: "Team")).limitsHeader == "Plan usage limits · Team")
        #expect(Self.model(usage: Self.usage(plan: "Claude")).limitsHeader == "Plan usage limits · Claude")
        #expect(StatusBarModel.planName("Claude ") == nil)
        #expect(Self.model(usage: Self.usage(plan: "Claude Pro")).accountName == "Personal")
    }

    @Test func noPlanIsJustPlanUsageLimits() {
        #expect(Self.model(usage: Self.usage()).limitsHeader == "Plan usage limits")
        #expect(Self.model().limitsHeader == "Plan usage limits")
    }

    // MARK: Footer

    @Test func theFooterSaysHowOldTheFiguresAre() {
        func footer(updated age: TimeInterval) -> String? {
            Self.model(usage: Self.usage(fiveHour: UsageWindow(utilization: 0.2), updatedAt: Self.now.addingTimeInterval(-age))).footer
        }
        #expect(footer(updated: 20) == "Updated just now")
        #expect(footer(updated: 4 * 60) == "Updated 4 min ago")
        #expect(footer(updated: 2 * 3600 + 60) == "Updated 2 hr ago")
        #expect(footer(updated: 2 * 86400) == "Updated 2 days ago")
        // The largest unit, floored: never rounded up.
        #expect(footer(updated: 59 * 60 + 59) == "Updated 59 min ago")
        #expect(footer(updated: 3600) == "Updated 1 hr ago")
        #expect(footer(updated: 3600 + 59 * 60) == "Updated 1 hr ago")
        #expect(footer(updated: 23 * 3600 + 40 * 60) == "Updated 23 hr ago")
        #expect(footer(updated: 86400) == "Updated 1 day ago")
        #expect(footer(updated: 36 * 3600) == "Updated 1 day ago")
        // A clock skewed ahead of the daemon's never reads "in the future".
        #expect(footer(updated: -30) == "Updated just now")
    }

    @Test func theFooterShowsOnlyWithAWindow() {
        #expect(Self.model().footer == nil)
        #expect(Self.model(usage: Self.usage(plan: "Claude Pro")).footer == nil)
        #expect(Self.model(usage: Self.usage(sevenDay: UsageWindow(utilization: 0.1))).footer == "Updated just now")
    }

    // MARK: Picks

    @Test func aPickMergesIntoTheAgentsOwnSettings() {
        let own = AgentSettings(model: "haiku", effort: "low")
        let model = Self.model(Self.agent(settings: own), projectDefaults: AgentSettings(permissionMode: "plan"))
        #expect(model.pickModel("opus") == AgentSettings(model: "opus", effort: "low"))
        #expect(model.pickEffort("max") == AgentSettings(model: "haiku", effort: "max"))
        #expect(model.pickMode("auto") == AgentSettings(model: "haiku", effort: "low", permissionMode: "auto"))
        #expect(Self.model().pickEffort("high") == AgentSettings(effort: "high"))
    }

    @Test func pickingDefaultSendsClaudesDefaultEvenOverAProjectModel() {
        let model = Self.model(Self.agent(settings: AgentSettings(model: "haiku", effort: "low")), projectDefaults: AgentSettings(model: "opus"))
        #expect(model.pickModel("default") == AgentSettings(model: "default", effort: "low"))
        // Once applied, Default is checked, over the project's Opus.
        let picked = Self.model(
            Self.agent(settings: AgentSettings(model: "default", effort: "low"), effective: AgentSettings(model: "default")),
            projectDefaults: AgentSettings(model: "opus"))
        #expect(picked.checkedModel == "default")
        #expect(picked.modelLabel == "Default (recommended)")
        let reported = Self.model(Self.agent(settings: AgentSettings(model: "default")), projectDefaults: AgentSettings(model: "opus"))
        #expect(reported.checkedModel == "default")
    }

    @Test func pickingWhatAlreadyRunsStillPicks() {
        let model = Self.model(Self.agent(settings: AgentSettings(effort: "low"), effective: AgentSettings(effort: "low")))
        #expect(model.pickEffort("low") == AgentSettings(effort: "low"))
    }

    @Test func anUnknownRunningModelChecksNothing() {
        // The catalog has a Default entry, but neither it nor any alias resolves to what runs.
        let catalog = [
            ModelInfo(value: "default", resolvedModel: "claude-opus-5", displayName: "Default"),
            ModelInfo(value: "haiku", resolvedModel: "claude-haiku-5", displayName: "Haiku"),
        ]
        let model = Self.model(Self.agent(effective: AgentSettings(model: "claude-next-3")), catalog: catalog)
        #expect(model.checkedModel == nil)
        // The built-in catalog alike.
        #expect(Self.model(Self.agent(effective: AgentSettings(model: "claude-next-3"))).checkedModel == nil)
        // A pick the catalog lacks checks nothing either.
        #expect(Self.model(Self.agent(settings: AgentSettings(model: "claude-next-1"))).checkedModel == nil)
    }

    // MARK: Providers

    static let claudeInfo = ProviderInfo(
        id: .claude, displayName: "Claude", available: true,
        permissionModes: AgentSettings.permissionModes.map { ModeInfo(value: $0, label: $0.capitalized, dangerous: $0 == "bypassPermissions") },
        effortLevels: AgentSettings.effortLevels, usageWindows: true)

    static let otherInfo = ProviderInfo(
        id: "codex", displayName: "Codex", available: true,
        permissionModes: [ModeInfo(value: "default", label: "Ask me"), ModeInfo(value: "yolo", label: "Full access", dangerous: true)],
        effortLevels: [], usageWindows: false)

    @Test func claudeInfoMatchesNoProvider() {
        let usage = Self.usage(
            fiveHour: UsageWindow(utilization: 0.2, resetsAt: Self.now.addingTimeInterval(3600)),
            sevenDay: UsageWindow(utilization: 0.4, resetsAt: Self.now.addingTimeInterval(86400 * 2)), plan: "Claude Pro")
        let agent = Self.agent(effective: AgentSettings(model: "opus", effort: "high", permissionMode: "default"))
        let none = Self.model(agent, usage: usage)
        let claude = Self.model(agent, usage: usage, provider: Self.claudeInfo)
        #expect(claude == none)
        #expect(claude.modes == StatusBarModel.claudeModes)
        #expect(!claude.modes.contains("dontAsk") && claude.modes.count == 5)
        #expect(claude.label(forMode: "plan") == none.label(forMode: "plan"))
        #expect(claude.effortLevels == none.effortLevels)
        #expect(claude.showsEffort && claude.showsUsage)
        #expect(claude.limitsHeader == "Plan usage limits · Pro")
        #expect(claude.fiveHour?.title == "5-hour limit" && claude.sevenDay?.title == "Weekly limit")
    }

    @Test func aClaudeNotYetReportedKeepsItsBuiltInLists() {
        let model = Self.model(provider: .unknown(.claude))
        #expect(model.modes == StatusBarModel.claudeModes)
        #expect(model.showsEffort && model.showsUsage)
        #expect(model.effortLevels == AgentSettings.effortLevels)
    }

    @Test func anotherProviderOffersItsOwnModesAndLabels() {
        let model = Self.model(
            Self.agent(effective: AgentSettings(permissionMode: "default")), catalog: [], provider: Self.otherInfo)
        #expect(model.modes == ["default", "yolo"])
        #expect(model.modeLabel == "Ask me")
        #expect(model.checkedMode == "default")
        #expect(model.label(forMode: "yolo") == "Full access")
        #expect(model.pickMode("yolo").permissionMode == "yolo")
    }

    @Test func emptyEffortsHideTheEffortMenuAndUsageCanBeHidden() {
        let model = Self.model(provider: Self.otherInfo)
        #expect(model.effortLevels.isEmpty)
        #expect(!model.showsEffort)
        #expect(!model.showsUsage)
    }

    @Test func anotherProviderHasNoClaudeModelSplitOrBuiltInAliases() {
        let catalog = [ModelInfo(value: "gpt-5", displayName: "GPT 5"), ModelInfo(value: "claude-lookalike", displayName: "Lookalike")]
        let model = Self.model(catalog: catalog, provider: Self.otherInfo)
        #expect(model.primaryModels.map(\.value) == ["gpt-5", "claude-lookalike"])
        #expect(model.otherModels.isEmpty)
        #expect(Self.model(catalog: [], provider: Self.otherInfo).models.isEmpty)
    }

    @Test func anotherProviderKeepsItsPlanName() {
        let usage = Self.usage(fiveHour: UsageWindow(utilization: 0.1), plan: "Claude Max")
        #expect(Self.model(usage: usage, provider: Self.otherInfo).limitsHeader == "Plan usage limits · Claude Max")
    }

    @Test func anUnknownProviderOffersNothingAndDoesNotCrash() {
        let model = Self.model(Self.agent(effective: AgentSettings(model: "x", effort: "high", permissionMode: "plan")), provider: .unknown("mystery"))
        #expect(model.modes.isEmpty)
        #expect(!model.showsEffort && !model.showsUsage)
        #expect(model.effortLevels.isEmpty)
        #expect(model.modeLabel == "plan")
    }

    @Test func theModeMenuIsHiddenWithoutModes() {
        #expect(Self.model(provider: .unknown("mystery")).showsModes == false)
        #expect(Self.model(provider: Self.otherInfo).showsModes)
        #expect(Self.model().showsModes && Self.model(provider: Self.claudeInfo).showsModes)
    }

    @Test func theModelMenuIsHiddenWithoutModels() {
        // Another provider with no catalog has no built-in aliases to offer.
        #expect(Self.model(catalog: [], provider: Self.otherInfo).showsModels == false)
        #expect(Self.model(provider: Self.otherInfo).showsModels)
        // Claude keeps its built-in aliases while the catalog is unknown.
        #expect(Self.model(catalog: []).showsModels)
        #expect(Self.model(catalog: [], provider: Self.claudeInfo).showsModels)
    }

    @Test func absurdWindowLengthsDoNotTrapAndFallBack() {
        for minutes in [Int.max, Int.max / 60 + 1, Int.min, -5, 0, StatusBarModel.maxWindowMinutes + 1] {
            let usage = Self.usage(
                fiveHour: UsageWindow(utilization: 0.3, resetsAt: Self.now.addingTimeInterval(3600), durationMinutes: minutes))
            let row = Self.model(usage: usage).fiveHour
            #expect(row?.title == "5-hour limit")
            #expect(row?.elapsed.map { (0...1).contains($0) } == true)
        }
        let seven = Self.usage(sevenDay: UsageWindow(utilization: 0.3, durationMinutes: Int.max))
        #expect(Self.model(usage: seven).sevenDay?.title == "Weekly limit")
    }

    @Test func dayWordingDoesNotGroupBigNumbers() {
        let usage = Self.usage(fiveHour: UsageWindow(utilization: 0.1, durationMinutes: 1440 * 365))
        #expect(Self.model(usage: usage).fiveHour?.title == "365-day limit")
        let big = Self.usage(fiveHour: UsageWindow(utilization: 0.1, durationMinutes: 1440 * 366))
        #expect(Self.model(usage: big).fiveHour?.title == "366-day limit")
    }

    @Test func windowTitlesFollowTheirLength() {
        func title(_ minutes: Int?) -> String? {
            Self.model(usage: Self.usage(fiveHour: UsageWindow(utilization: 0.1, durationMinutes: minutes))).fiveHour?.title
        }
        #expect(title(300) == "5-hour limit")
        #expect(title(10_080) == "Weekly limit")
        #expect(title(120) == "2-hour limit")
        #expect(title(4320) == "3-day limit")
        #expect(title(90) == "90-minute limit")
        #expect(title(nil) == "5-hour limit")
        #expect(title(0) == "5-hour limit")
        #expect(title(-5) == "5-hour limit")
        let weekly = Self.model(usage: Self.usage(sevenDay: UsageWindow(utilization: 0.1))).sevenDay
        #expect(weekly?.title == "Weekly limit")
    }

    @Test func aWindowsLengthDrivesItsElapsedFraction() throws {
        let reset = Self.now.addingTimeInterval(3600)
        let row = try #require(Self.model(usage: Self.usage(fiveHour: UsageWindow(utilization: 0.1, resetsAt: reset, durationMinutes: 120))).fiveHour)
        #expect(try #require(row.elapsed) == 0.5)
    }
}
