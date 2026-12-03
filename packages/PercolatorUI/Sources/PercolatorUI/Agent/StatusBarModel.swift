import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the composer's toolbar row shows and sends (#1071): the model, effort and mode labels and menus, the usage gauge
/// and its popover rows, and the merged settings a pick sends. Pure, so the wording and the merges are tested; `now`,
/// `locale` and `timeZone` are injected for that.
public struct StatusBarModel: Equatable, Sendable {
    public struct Input: Equatable, Sendable {
        public var agent: Agent
        /// The agent's project's layered defaults its provider accepts (`SettingsModel.agentDefaults`).
        public var projectDefaults: AgentSettings?
        /// What a new session in this project would start with (project `agent.*`, else the host's or CLI's default,
        /// `AgentDefaultsPresentation.newSession`): the settings chip names only what differs (#1072). Nil while unknown.
        public var newSessionDefaults: AgentSettings?
        /// The session's provider catalog (`DaemonStore.modelCatalog(for:)`); empty falls back to the built-in aliases.
        public var catalog: [ModelInfo]
        /// The session's account's usage windows.
        public var usage: AccountUsage?
        public var accountName: String
        /// The agent's usage limit is in force.
        public var limitActive: Bool
        /// What the agent's provider supports (`DaemonStore.providerInfo(for:)`); nil, and Claude's own entry while it is
        /// unavailable (not yet reported), mean Claude's built-in modes, efforts, models and usage windows.
        public var provider: ProviderInfo?
        /// `usage`'s key (`Account.usageKey`), refreshed when the popover opens (#826); nil refreshes nothing.
        public var usageAccount: AccountID?
        /// When the limit in force ends (#936); re-checked against `now`, so the chip drops while the bar is on screen.
        public var limitResetsAt: Date?

        public init(
            agent: Agent, projectDefaults: AgentSettings?, catalog: [ModelInfo], usage: AccountUsage?, accountName: String,
            limitActive: Bool, provider: ProviderInfo? = nil, usageAccount: AccountID? = nil,
            limitResetsAt: Date? = nil
        ) {
            self.limitResetsAt = limitResetsAt
            self.usageAccount = usageAccount
            self.provider = provider
            self.agent = agent
            self.projectDefaults = projectDefaults
            self.catalog = catalog
            self.usage = usage
            self.accountName = accountName
            self.limitActive = limitActive
        }

        /// The input with the values the toolbar reads itself (`ComposerToolbar`): a given value (nil too) replaces the
        /// host's; none keeps it. `context` (#630) is current with `agent.context`, which `agent` lags behind.
        func reading(context: ContextUsage?? = .none) -> Self {
            var input = self
            if case .some(let context) = context { input.agent.context = context }
            return input
        }
    }

    /// A usage level. The context gauge takes it from how full it is (`level(for:)`); a usage window from its pace
    /// (`UsagePace`).
    public enum Level: Equatable, Sendable { case normal, warning, critical }

    /// One usage window row of the popover.
    public struct WindowRow: Equatable, Sendable {
        /// "5-hour limit", "Weekly limit".
        public var title: String
        /// Utilization, 0...1.
        public var fraction: Double
        /// How much of the window has passed (0...1); nil without a reset time.
        public var elapsed: Double?
        /// "21%", or a dash past the reset (no invented 0 %).
        public var percentText: String
        /// "Resets in 3 hr 38 min", "Resets Sat 5:00 AM", "Reset at 4:10 PM" past the reset, empty without a reset time.
        public var resetText: String
        public var isPastReset: Bool
        /// The percent's and the fill's colour level (`UsagePace`); normal past the reset.
        public var level: Level
        /// On pace to run out before its reset (`UsagePace`): a warning glyph after the title (#826).
        public var atRisk = false
        /// At risk: how long before the reset it runs out ("18 hr").
        public var shortfall: String?
        /// The quota left over the time left; 0 used up. Ranks the plan-limit chip's windows.
        var headroom: Double?

        /// What the bar fills: the utilization, or nothing past the reset (the figure is stale).
        public var barFraction: Double { isPastReset ? 0 : fraction }

        /// The row's accessibility value: "21%, Resets in 2 hr"; past the reset only "Reset at 4:10 PM" (no dash);
        /// without a reset time only the percent.
        public var spoken: String {
            (isPastReset ? [resetText] : [percentText, resetText]).filter { !$0.isEmpty }.joined(separator: ", ")
        }

        /// The row's accessibility label, carrying the figures too (a group exposes no value to every reader):
        /// "5-hour limit, 21%, Resets in 2 hr"; at risk "Weekly limit, at risk, 64%, …".
        public var accessibilityLabel: String {
            StatusBarModel.spokenLabel(atRisk ? "\(title), \(String(localized: "at risk", bundle: #bundle))" : title, spoken)
        }
    }

    /// The modes Claude's mode menu offers (Claude's `default` is `manual`; `dontAsk` isn't offered).
    public static let claudeModes = ["manual", "acceptEdits", "plan", "auto", "bypassPermissions"]
    /// Claude's modes under the old name, for callers without a model instance; an instance's `modes` is the one to use,
    /// since another provider's differ.
    public static var modes: [String] { claudeModes }
    /// The aliases offered while the host's catalog is unknown.
    public static let builtInModels = [
        ModelInfo(value: defaultModelValue, displayName: "Default"),
        ModelInfo(value: "opus", displayName: "Opus"),
        ModelInfo(value: "sonnet", displayName: "Sonnet"),
        ModelInfo(value: "haiku", displayName: "Haiku"),
        ModelInfo(value: "fable", displayName: "Fable"),
    ]
    /// The catalog's "use Claude's default" entry. Picking it sends the alias itself (never a cleared pick, which would
    /// fall back to a project or config model), so it always means Claude's default.
    public static let defaultModelValue = "default"
    static let fiveHourWindow: TimeInterval = 5 * 3600
    static let sevenDayWindow: TimeInterval = 7 * 86400
    static let dash = "—"

    public let modelLabel: String
    /// The provider refused the agent's model (#814): the chip turns to the error tone and its menu says why first. Nil
    /// when none.
    public let modelProblemNote: String?
    public let effortLabel: String
    public let modeLabel: String
    public let models: [ModelInfo]
    public let primaryModels: [ModelInfo]
    public let otherModels: [ModelInfo]
    public let effortLevels: [String]
    /// The mode values the mode menu offers: the provider's own (Claude's built-in list without a provider).
    public let modes: [String]
    /// A new session's effort and mode (`Input.newSessionDefaults`, the mode normalized); nil while unknown.
    let defaultEffort: String?
    let defaultMode: String?
    /// The provider's display name.
    let providerName: String
    /// The offered modes that let the agent act unattended (`AgentSettings.isDangerous`).
    private let unattendedModes: [String]
    /// The effort menu is shown (the provider has effort levels).
    public let showsEffort: Bool
    /// The usage gauge and its popover are shown (the provider reports usage windows).
    public let showsUsage: Bool
    /// The provider is Claude (or unknown yet, which behaves as Claude).
    public let isClaude: Bool
    /// The mode menu has entries (a non-Claude provider that is unavailable or unknown offers none, so the menu is hidden).
    public var showsModes: Bool { !modes.isEmpty }
    /// The model menu has entries (a provider without a catalog and without built-in aliases offers none, so it is hidden).
    public var showsModels: Bool { !models.isEmpty }
    private let choices: ProviderChoices
    /// The model menu's checked value: the pick, else what runs (Default when nothing is picked or known to run); nil
    /// when the catalog can't name it.
    public let checkedModel: String?
    public let checkedEffort: String?
    public let checkedMode: String?
    public let gaugeText: String
    /// Context used over the window (0...1); nil when either is unknown.
    public let contextFraction: Double?
    /// The gauge's level: context only (the plan limits have their own chip).
    public let level: Level
    /// The gauge's text beside its ring: "68k / 200k", "68k" while the window is unknown, a dash before the first reply.
    public let gaugeFigure: String
    /// The gauge's accessibility value: "68k of 200k used, 34%", plus ", warning" / ", critical" at those levels.
    public let gaugeSpoken: String
    /// The gauge's hover text: `68k of 200k used · 34%`.
    public let gaugeHeader: String
    /// The popover's context detail: "86k of 1M", "86k" when the window is unknown, "No reply yet" before any.
    public let contextDetail: String
    /// The context percent's and bar's colour level (normal while the window is unknown).
    public let contextLevel: Level
    /// The context item's accessibility value: "86k of 1M, 9%"; just the detail without a percent ("86k", "No reply yet").
    public let contextSpoken: String
    /// The context item's accessibility label: "Context, 86k of 1M, 9%".
    public let contextAccessibilityLabel: String
    public let fiveHour: WindowRow?
    public let sevenDay: WindowRow?
    /// Per-model weekly windows (`modelRows`); empty without any.
    public let modelWeekly: [WindowRow]
    /// "Plan usage limits · Pro" (the plan without its leading "Claude "), or just "Plan usage limits".
    public let limitsHeader: String
    /// The session's account, shown at the right of the limits header.
    public let accountName: String
    /// "Updated just now", "Updated 4 min ago"; nil without a usage window.
    public let footer: String?
    /// The account has a 5-hour, weekly or per-model window; else the popover says usage appears after the first reply.
    public let hasWindows: Bool
    /// The popover's pace headline and the rows' hints (#826).
    public let pace: UsagePace
    /// The usage key the popover refreshes when it opens (`Input.usageAccount`).
    public let usageAccount: AccountID?
    /// The plan-limit chip (#936); nil when no window is behind its pace or used up and no limit is in force.
    public let limitChip: LimitChip?

    private let agentSettings: AgentSettings

    public init(_ input: Input, now: Date, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) {
        let effective = input.agent.effective ?? AgentSettings()
        let resolved = (input.agent.settings ?? AgentSettings()).over(input.projectDefaults)
        agentSettings = input.agent.settings ?? AgentSettings()

        let choices = ProviderChoices(provider: input.provider)
        let isClaude = choices.isClaude
        self.isClaude = isClaude
        self.choices = choices
        modes = choices.modes
        unattendedModes = choices.modes.filter { AgentSettings.isDangerous(mode: $0, for: input.provider) }
        providerName = ProviderDisplay.name(for: input.provider)
        defaultEffort = input.newSessionDefaults?.effort
        defaultMode = input.newSessionDefaults?.permissionMode.map { choices.normalized(mode: $0) }
        let providerEfforts = choices.efforts
        showsEffort = !providerEfforts.isEmpty
        showsUsage = choices.usageWindows

        let models = choices.models(catalog: input.catalog)
        self.models = models
        primaryModels = models.filter { !(isClaude && Self.isFullName($0.value)) }
        otherModels = models.filter { isClaude && Self.isFullName($0.value) }

        let checked = Self.checkedModel(pick: resolved.model, running: effective.model, in: models)
        checkedModel = checked
        modelLabel = Self.modelLabel(running: effective.model, pick: resolved.model, in: models)
        modelProblemNote = input.agent.modelProblem.map {
            ModelProblemBannerModel(problem: $0, providerName: ProviderDisplay.name(for: input.provider)).title
        }
        let entry = checked.flatMap { value in models.first { $0.value == value } }
        effortLevels = providerEfforts.isEmpty ? [] : (entry?.effortLevels.flatMap { $0.isEmpty ? nil : $0 } ?? providerEfforts)
        let effort = effective.effort ?? resolved.effort
        checkedEffort = effort
        effortLabel = effort.map { Self.effortLabel($0) } ?? Self.dash
        let mode = (effective.permissionMode ?? resolved.permissionMode).map { choices.normalized(mode: $0) }
        checkedMode = mode
        modeLabel = mode.map { choices.label(forMode: $0) } ?? Self.dash

        let context = input.agent.context
        contextFraction = context.flatMap { usage in
            usage.windowTokens.flatMap { $0 > 0 ? min(1, max(0, Double(usage.usedTokens) / Double($0))) : nil }
        }
        gaugeText = contextFraction.map(Self.percent) ?? Self.dash
        contextLevel = contextFraction.map { Self.level(for: $0) } ?? .normal
        contextDetail = context.map { usage in
            let used = Self.tokens(usage.usedTokens)
            return usage.windowTokens.map { String(localized: "\(used) of \(Self.tokens($0))", bundle: #bundle) } ?? used
        } ?? String(localized: "No reply yet", bundle: #bundle)
        contextSpoken = contextFraction == nil ? contextDetail : "\(contextDetail), \(gaugeText)"
        contextAccessibilityLabel = Self.spokenLabel(Self.contextTitle, contextSpoken)

        let usage = input.usage
        let pace = UsagePace(usage, now: now, locale: locale, timeZone: timeZone)
        self.pace = pace
        usageAccount = input.usageAccount
        fiveHour = usage?.fiveHour.map {
            Self.windowRow(
                $0, fallbackTitle: Self.fiveHourTitle, fallbackLength: Self.fiveHourWindow, now: now, locale: locale, timeZone: timeZone,
                verdict: pace.fiveHour)
        }
        sevenDay = usage?.sevenDay.map {
            Self.windowRow(
                $0, fallbackTitle: Self.sevenDayTitle, fallbackLength: Self.sevenDayWindow, now: now, locale: locale, timeZone: timeZone,
                verdict: pace.sevenDay)
        }
        // The headline may name a model's limit: its row is shown too.
        modelWeekly = Self.modelRows(usage, pace: pace, now: now, locale: locale, timeZone: timeZone)
        hasWindows = fiveHour != nil || sevenDay != nil || !modelWeekly.isEmpty
        limitsHeader = Self.limitsHeader(plan: usage?.plan, stripClaude: isClaude)
        accountName = input.accountName
        let limitInForce = input.limitActive && (input.limitResetsAt.map { now < $0 } ?? true)
        limitChip = choices.usageWindows
            ? Self.limitChip(
                inForce: limitInForce, endsAt: input.limitResetsAt, rows: [fiveHour, sevenDay].compactMap(\.self) + modelWeekly,
                now: now, locale: locale, timeZone: timeZone)
            : nil

        level = contextLevel
        gaugeFigure = context.map { usage in
            let used = Self.tokens(usage.usedTokens)
            return usage.windowTokens.map { "\(used) / \(Self.tokens($0))" } ?? used
        } ?? Self.dash
        let levelWord: String? = switch level {
        case .normal: nil
        case .warning: String(localized: "warning", bundle: #bundle)
        case .critical: String(localized: "critical", bundle: #bundle)
        }
        gaugeSpoken = context == nil ? contextDetail : [
            context?.windowTokens == nil ? String(localized: "\(Self.tokens(context?.usedTokens ?? 0)) used", bundle: #bundle)
                : String(localized: "\(contextDetail) used", bundle: #bundle),
            contextFraction == nil ? nil : gaugeText, levelWord,
        ].compactMap(\.self).joined(separator: ", ")

        gaugeHeader = context == nil ? contextDetail : [
            context?.windowTokens == nil ? String(localized: "\(Self.tokens(context?.usedTokens ?? 0)) used", bundle: #bundle)
                : String(localized: "\(contextDetail) used", bundle: #bundle),
            contextFraction == nil ? nil : gaugeText,
        ].compactMap(\.self).joined(separator: " · ")

        // An entry with only a plan has no figures to date.
        footer = hasWindows ? usage.map { Self.updatedText($0.updatedAt, now: now, locale: locale) } : nil
    }

    /// `mode` lets this provider's agent act unattended.
    func isUnattended(mode: String) -> Bool { unattendedModes.contains(mode) }

    // MARK: Picks

    /// What a menu item sends: the full value to store, already merged with what is there.
    /// The agent's settings with `value` as its model (Default included: it is sent as `default`).
    public func pickModel(_ value: String) -> AgentSettings {
        var settings = agentSettings
        settings.model = value
        return settings
    }

    public func pickEffort(_ level: String) -> AgentSettings {
        var settings = agentSettings
        settings.effort = level
        return settings
    }

    public func pickMode(_ mode: String) -> AgentSettings {
        var settings = agentSettings
        settings.permissionMode = mode
        return settings
    }

    // MARK: Wording

    public static func effortLabel(_ level: String) -> String {
        switch level {
        case "low": String(localized: "Low", bundle: #bundle)
        case "medium": String(localized: "Medium", bundle: #bundle)
        case "high": String(localized: "High", bundle: #bundle)
        case "xhigh": String(localized: "Extra high", bundle: #bundle)
        case "max": String(localized: "Max", bundle: #bundle)
        default: level
        }
    }

    /// The mode's menu label: the provider's own for a non-Claude provider, Claude's wording otherwise.
    public func label(forMode mode: String) -> String {
        choices.label(forMode: mode)
    }

    public static func modeLabel(_ mode: String) -> String {
        switch normalizedMode(mode) {
        case "manual": String(localized: "Manual", bundle: #bundle)
        case "acceptEdits": String(localized: "Accept edits", bundle: #bundle)
        case "plan": String(localized: "Plan", bundle: #bundle)
        case "auto": String(localized: "Auto", bundle: #bundle)
        case "bypassPermissions": String(localized: "Bypass permissions", bundle: #bundle)
        case "dontAsk": String(localized: "Don't ask", bundle: #bundle)
        default: mode
        }
    }

    /// The context gauge's level for one fraction (0...1): warning at 80 %, critical at 95 %.
    public static func level(for fraction: Double) -> Level {
        if fraction >= 0.95 { return .critical }
        if fraction >= 0.80 { return .warning }
        return .normal
    }

    /// "950", "1.5k", "119k", "1M", "1.5M".
    static func tokens(_ count: Int) -> String {
        TokenCountText.compact(count)
    }

    /// "Resets in 3 hr 38 min" (minutes rounded up) under a day away, else "Resets Sat 5:00 AM"; "Reset at 4:10 PM" once
    /// it has passed. Durations, weekdays and times follow `locale`.
    static func resetText(_ resetsAt: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        let time = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).hour().minute()
        let interval = resetsAt.timeIntervalSince(now)
        guard interval > 0 else { return String(localized: "Reset at \(resetsAt.formatted(time))", bundle: #bundle) }
        if interval < 86400 {
            let minutes = max(1, Int((interval / 60).rounded(.up)))
            let relative = duration(minutes: minutes, units: [.hours, .minutes], locale: locale)
            return String(localized: "Resets in \(relative)", bundle: #bundle)
        }
        return String(localized: "Resets \(resetsAt.formatted(time.weekday(.abbreviated)))", bundle: #bundle)
    }

    static var contextTitle: String { String(localized: "Context", bundle: #bundle) }
    static var fiveHourTitle: String { String(localized: "5-hour limit", bundle: #bundle) }
    static var sevenDayTitle: String { String(localized: "Weekly limit", bundle: #bundle) }

    /// "Title, figures", or the title alone without figures.
    static func spokenLabel(_ title: String, _ spoken: String) -> String {
        spoken.isEmpty ? title : "\(title), \(spoken)"
    }

    /// "Plan usage limits · Pro" from "Claude Pro"; just "Plan usage limits" without a plan.
    static func limitsHeader(plan: String?, stripClaude: Bool = true) -> String {
        guard let name = planName(plan, stripClaude: stripClaude) else { return String(localized: "Plan usage limits", bundle: #bundle) }
        return String(localized: "Plan usage limits · \(name)", bundle: #bundle)
    }

    /// The plan without a leading "Claude " ("Claude Max (5x)" is "Max (5x)"); nil when nothing is left.
    static func planName(_ plan: String?, stripClaude: Bool = true) -> String? {
        guard let plan else { return nil }
        let prefix = "Claude "
        let name = (stripClaude && plan.hasPrefix(prefix) ? String(plan.dropFirst(prefix.count)) : plan).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// The plan-limit chip (#936): a limit in force (critical), else the worst window behind its pace or used up (#1050):
    /// critical before warning, then the least headroom.
    public struct LimitChip: Equatable, Sendable {
        /// "⚠︎ 5-hour 91% · 1 hr short" without the glyph; used up "5-hour 100%"; "Limit until 2:20 PM", "Limit reached".
        public var text: String
        /// For a narrow bar: without the shortfall.
        public var shortText: String
        /// For the narrowest bar: the figure alone ("91%"); a limit in force keeps its text.
        public var figureText: String
        public var level: Level
        /// "5-hour limit, 91%, 1 hr short, warning"; "Limit until …, critical".
        public var spoken: String
    }

    static func limitChip(inForce: Bool, endsAt: Date?, rows: [WindowRow], now: Date, locale: Locale, timeZone: TimeZone) -> LimitChip? {
        if inForce {
            let text: String
            if let endsAt {
                var calendar = Calendar(identifier: .gregorian)
                calendar.locale = locale
                calendar.timeZone = timeZone
                var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).hour().minute()
                if endsAt.timeIntervalSince(now) >= 86400 { style = style.weekday(.abbreviated) }
                text = String(localized: "Limit until \(endsAt.formatted(style))", bundle: #bundle)
            } else {
                text = String(localized: "Limit reached", bundle: #bundle)
            }
            return LimitChip(
                text: text, shortText: text, figureText: text, level: .critical, spoken: "\(text), \(String(localized: "critical", bundle: #bundle))")
        }
        let behind = rows.filter { !$0.isPastReset && $0.level != .normal }
        let worst = behind.min {
            $0.level == $1.level ? ($0.headroom ?? 0) < ($1.headroom ?? 0) : $0.level == .critical
        }
        guard let top = worst else { return nil }
        let suffix = " " + String(localized: "limit", bundle: #bundle)
        let name = top.title.hasSuffix(suffix) ? String(top.title.dropLast(suffix.count)) : top.title
        let word = top.level == .critical ? String(localized: "critical", bundle: #bundle) : String(localized: "warning", bundle: #bundle)
        let short = top.shortfall.map { String(localized: "\($0) short", bundle: #bundle) }
        let brief = "\(name) \(top.percentText)"
        return LimitChip(
            text: [brief, short].compactMap(\.self).joined(separator: " · "), shortText: brief, figureText: top.percentText, level: top.level,
            spoken: [top.title, top.percentText, short, word].compactMap(\.self).joined(separator: ", "))
    }

    /// The model menu item's accessibility id, `status-model-<value>`; the Default alias is `status-model-alias-default`.
    public static func modelItemID(_ value: String) -> String {
        value == defaultModelValue ? "status-model-alias-default" : "status-model-\(value)"
    }

    // MARK: Helpers

    /// A full model name ("claude-…") rather than an alias: listed under Other models.
    private static func isFullName(_ value: String) -> Bool { value.hasPrefix("claude-") }

    static func normalizedMode(_ mode: String) -> String { mode == "default" ? "manual" : mode }

    private static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

    /// The pick when there is one (nil when the catalog doesn't list it). Without a pick, what runs: its entry by value,
    /// else Default when it resolves to it, else another alias that does, else nothing (the catalog can't name it).
    /// With nothing picked or running, Default.
    private static func checkedModel(pick: String?, running: String?, in models: [ModelInfo]) -> String? {
        if let pick { return models.contains { $0.value == pick } ? pick : nil }
        let defaultEntry = models.first { $0.value == defaultModelValue }
        guard let running else { return defaultEntry?.value }
        if models.contains(where: { $0.value == running }) { return running }
        if let defaultEntry, defaultEntry.resolvedModel == running { return defaultEntry.value }
        return models.first { $0.resolvedModel == running }?.value
    }

    /// The running model's catalog name (by value, else by resolved name, an alias over Default), else its raw name, else
    /// the pick's, else a dash.
    private static func modelLabel(running: String?, pick: String?, in models: [ModelInfo]) -> String {
        func name(_ value: String) -> String? {
            if let exact = models.first(where: { $0.value == value }) { return exact.displayName }
            let resolved = models.filter { $0.resolvedModel == value }
            return (resolved.first { $0.value != defaultModelValue } ?? resolved.first)?.displayName
        }
        if let running { return name(running) ?? running }
        if let pick { return name(pick) ?? pick }
        return dash
    }

    /// A window's title from its length: "5-hour limit", "Weekly limit", "2-hour limit", "3-day limit", "90-minute limit".
    /// Without a usable length the caller's title.
    /// The longest window length taken at its word (a year); anything beyond is a bad figure and gets the fallback.
    static let maxWindowMinutes = 366 * 1440

    static func windowTitle(minutes: Int?, fallback: String) -> String {
        guard let minutes, minutes > 0, minutes <= maxWindowMinutes else { return fallback }
        if minutes == 300 { return fiveHourTitle }
        if minutes == 10_080 { return sevenDayTitle }
        if minutes % 1440 == 0 { return String(localized: "\(String(minutes / 1440))-day limit", bundle: #bundle) }
        if minutes % 60 == 0 { return String(localized: "\(String(minutes / 60))-hour limit", bundle: #bundle) }
        return String(localized: "\(String(minutes))-minute limit", bundle: #bundle)
    }

    /// One usage window as a popover row; the sidebar footer builds its rows with it too.
    static func windowRow(
        _ window: UsageWindow, fallbackTitle: String, fallbackLength: TimeInterval, now: Date, locale: Locale, timeZone: TimeZone,
        verdict: UsagePace.Verdict?
    ) -> WindowRow {
        let title = windowTitle(minutes: window.durationMinutes, fallback: fallbackTitle)
        let length = windowLength(window, fallback: fallbackLength)
        let fraction = min(1, max(0, window.utilization))
        let elapsed = window.resetsAt.map { min(1, max(0, (length - $0.timeIntervalSince(now)) / length)) }
        let isPastReset = window.resetsAt.map { $0 <= now } ?? false
        var row = WindowRow(
            title: title, fraction: fraction, elapsed: elapsed, percentText: isPastReset ? dash : percent(fraction),
            resetText: window.resetsAt.map { resetText($0, now: now, locale: locale, timeZone: timeZone) } ?? "",
            isPastReset: isPastReset, level: verdict?.level ?? .normal, atRisk: verdict?.isAtRisk ?? false)
        switch verdict {
        case let .atRisk(_, headroom, runsOut, resetsAt):
            row.shortfall = UsagePace.earliness(resetsAt.timeIntervalSince(runsOut))
            row.headroom = headroom
        case .reached: row.headroom = 0
        case .onTrack, nil: break
        }
        return row
    }

    /// A window's length in seconds: its own (`durationMinutes`, when usable), else `fallback`. The bar's tick and the
    /// pace (`UsagePace`) both place the window's start by it.
    static func windowLength(_ window: UsageWindow, fallback: TimeInterval) -> TimeInterval {
        window.durationMinutes.flatMap { $0 > 0 && $0 <= maxWindowMinutes ? TimeInterval($0) * 60 : nil } ?? fallback
    }

    /// The per-model weekly rows in the daemon's order (at most `AccountUsage.maxModelWindows`), each titled with its
    /// model's name and carrying its pace hint. The sidebar footer builds its rows with it too.
    static func modelRows(_ usage: AccountUsage?, pace: UsagePace, now: Date, locale: Locale, timeZone: TimeZone) -> [WindowRow] {
        (usage?.modelWeekly ?? []).prefix(AccountUsage.maxModelWindows).enumerated().map { index, model in
            var row = windowRow(
                model.window, fallbackTitle: model.name, fallbackLength: sevenDayWindow, now: now, locale: locale, timeZone: timeZone,
                verdict: pace.modelWeekly.indices.contains(index) ? pace.modelWeekly[index] : nil)
            // The model's name, not a title derived from the window's length.
            row.title = model.name
            return row
        }
    }

    /// "Updated just now" under a minute, else "Updated 4 min ago", "Updated 1 hr ago", "Updated 1 day ago": the largest
    /// unit only, floored (1 h 59 min is "1 hr", never rounded up to "2 hr").
    static func updatedText(_ date: Date, now: Date, locale: Locale) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        guard minutes >= 1 else { return String(localized: "Updated just now", bundle: #bundle) }
        let unit = if minutes >= 1440 { 1440 } else if minutes >= 60 { 60 } else { 1 }
        let age = duration(minutes: minutes / unit * unit, units: [.days, .hours, .minutes], locale: locale, maximumUnitCount: 1)
        return String(localized: "Updated \(age) ago", bundle: #bundle)
    }

    /// Foundation's abbreviated duration ("3 hr 38 min", "52 min") in `locale`.
    private static func duration(
        minutes: Int, units: Set<Duration.UnitsFormatStyle.Unit>, locale: Locale, maximumUnitCount: Int? = nil
    ) -> String {
        var style = Duration.UnitsFormatStyle(allowedUnits: units, width: .condensedAbbreviated, maximumUnitCount: maximumUnitCount)
        style.locale = locale
        return Duration.seconds(Double(minutes) * 60).formatted(style)
    }
}
