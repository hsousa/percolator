import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The agent's notices as cards' content (#1513): what stops, or changes, the next message. Pure.
enum AgentNoticeCard {
    /// The provider isn't registered on the host or can't run there (#235, #457): the composer is disabled, the transcript
    /// stays readable. Switch moves an agent that can still move; New Session… is offered when no switch is.
    static func providerUnavailable(
        _ block: ProviderBlock, recovery: ProviderRecovery, state: ProviderRecoveryState, offersNewSession: Bool, offersArchive: Bool
    ) -> Notice {
        let searched = ProviderBannerText.help(for: block)
        var details: [Notice.Detail] = []
        if let searched { details.append(.init(searched, id: "provider-unavailable-searched", isOneLine: true)) }
        details.append(.init(ProviderBannerText.note(for: block, offer: recovery.offer), id: "provider-unavailable-note"))
        if let result = state.result { details.append(.init(result, id: "provider-unavailable-result", isError: true)) }

        let busy = state.isChecking || state.isSwitching
        var actions: [Notice.Action] = []
        if recovery.checkAgain != nil {
            actions.append(.init(
                id: checkAgain, title: String(localized: "Check Again", bundle: #bundle), isDisabled: busy, isBusy: state.isChecking))
        }
        if recovery.openSettings != nil {
            actions.append(.init(id: openSettings, title: String(localized: "Open Settings…", bundle: #bundle)))
        }
        let targets = recovery.onSwitch == nil ? [] : recovery.offer.targets
        if let only = targets.first, targets.count == 1 {
            actions.append(.init(id: switchProvider, title: ProviderBannerText.switchTitle(only), isDisabled: busy))
        } else if targets.count > 1 {
            actions.append(.init(
                id: switchProvider, title: String(localized: "Switch Provider", bundle: #bundle),
                choices: targets.map {
                    .init(id: "provider-unavailable-switch-\($0.id.rawValue)", value: $0.id.rawValue, title: ProviderBannerText.switchTitle($0))
                },
                isDisabled: busy))
        } else if offersNewSession {
            actions.append(.init(id: newSession, title: String(localized: "New Session…", bundle: #bundle)))
        }
        if offersArchive { actions.append(.init(id: archive, title: String(localized: "Archive", bundle: #bundle))) }
        return Notice(
            .providerUnavailable, .error, title: ProviderBannerText.message(for: block), titleID: "provider-unavailable-reason",
            titleHelp: searched, details: details, actions: actions)
    }

    static func startError(_ message: String) -> Notice {
        Notice(.startError, .error, title: message, titleID: "composer-start-error", titleLines: 4)
    }

    /// The provider refuses the agent's model (#814): never dropped by itself, the person picks. The refused one is left out.
    static func modelProblem(_ problem: AgentModelProblem, providerName: String, models: [ModelInfo]) -> Notice {
        let model = ModelProblemBannerModel(problem: problem, providerName: providerName)
        var actions: [Notice.Action] = []
        if let title = model.useDefaultTitle { actions.append(.init(id: useDefaultModel, title: title)) }
        actions.append(.init(
            id: pickModel, title: String(localized: "Pick model…", bundle: #bundle),
            choices: models.filter { $0.value != problem.model }.map {
                .init(id: "model-problem-pick-\($0.value)", value: $0.value, title: $0.displayName)
            }))
        return Notice(.modelProblem, .error, title: model.title, details: [.init(model.detail)], actions: actions)
    }

    /// The account is at a usage limit: a wait, not a failure. Nil once the limit passed its reset.
    static func limit(_ model: LimitBannerModel, accounts: [AccountPickerEntry], offersUsage: Bool) -> Notice? {
        guard model.isActive else { return nil }
        let detail = [model.resetText, model.accountName].compactMap(\.self).joined(separator: " · ")
        var actions: [Notice.Action] = []
        if offersUsage { actions.append(.init(id: usage, title: String(localized: "Get more usage", bundle: #bundle))) }
        if model.showsSwitchAccount {
            actions.append(.init(
                id: switchAccount, title: String(localized: "Switch account", bundle: #bundle),
                choices: accounts.map { entry in
                    .init(
                        id: "limit-switch-account-\(entry.id)", value: entry.id,
                        title: entry.subtitle.map { "\(entry.title) (\($0))" } ?? entry.title)
                }))
        }
        return Notice(.limit, .warning, symbol: "clock.fill", title: model.title, details: detail.isEmpty ? [] : [.init(detail)], actions: actions)
    }

    static let checkAgain = "provider-unavailable-check-again"
    static let openSettings = "provider-unavailable-open-settings"
    static let switchProvider = "provider-unavailable-switch"
    static let newSession = "provider-unavailable-new-session"
    static let archive = "provider-unavailable-archive"
    static let useDefaultModel = "model-problem-use-default"
    static let pickModel = "model-problem-pick"
    static let usage = "limit-usage"
    static let switchAccount = "limit-switch-account"
}

/// Check Again and Switch under way, and what they answered, for the agent they were asked for: another agent shown in the
/// kept surface (ADR 0016) starts fresh.
struct ProviderRecoveryState: Equatable {
    var agent: AgentID?
    var isChecking = false
    var isSwitching = false
    /// "Still unavailable." or the error.
    var result: String?

    func of(_ agent: AgentID) -> ProviderRecoveryState { self.agent == agent ? self : ProviderRecoveryState(agent: agent) }
}

/// Re-reads the clock every 30 s while a limit shows, so one that passes its reset goes without the daemon; never otherwise.
struct LimitSchedule: TimelineSchedule, Equatable {
    let isLimited: Bool
    var interval: TimeInterval = 30

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var next: Date? = startDate
        return AnyIterator { [isLimited, interval] in
            guard let current = next else { return nil }
            next = isLimited ? current.addingTimeInterval(interval) : nil
            return current
        }
    }
}

/// The agent's notices above its composer, all in one place: they say why the next message can't go. Kept across agents
/// (its menus are AppKit pop-ups, #794): per-agent state in `ProviderRecoveryState`.
struct AgentNotices: View {
    let agent: AgentID
    let provider: ProviderInfo?
    let block: ProviderBlock?
    let recovery: ProviderRecovery
    let onNewSession: (() -> Void)?
    let onArchive: (() -> Void)?
    let startError: String?
    let modelProblem: AgentModelProblem?
    let models: [ModelInfo]
    let onFixModel: ((ModelProblemFix.Action) -> Void)?
    let limit: AgentLimit?
    let limitAccountName: String?
    let limitAutoResumes: Bool
    let accountChoices: [AccountPickerEntry]
    let onSwitchAccount: ((AccountID?) -> Void)?
    let onOpenURL: (URL) -> Void
    var mergeQueue = AgentMergeQueue()

    @State private var recovering = ProviderRecoveryState()

    var body: some View {
        TimelineView(LimitSchedule(isLimited: limit != nil || mergeQueue.landing?.isRunning == true)) { context in
            NoticeStack(items(now: context.date), insets: Self.insets, scope: agent)
        }
        // An answer is about one outage: the next one starts without it.
        .onChange(of: block == nil) { recovering = ProviderRecoveryState(agent: agent) }
    }

    /// The card's edges line up with the composer bubble's below it.
    private static let insets = EdgeInsets(
        top: Spacing.s, leading: ComposerMetrics.capsulePadding, bottom: 0, trailing: ComposerMetrics.capsulePadding)

    private func items(now: Date) -> [NoticeItem] {
        var notices: [Notice] = []
        if let block {
            notices.append(AgentNoticeCard.providerUnavailable(
                block, recovery: recovery, state: recovering.of(agent), offersNewSession: onNewSession != nil, offersArchive: onArchive != nil))
        }
        if let startError { notices.append(AgentNoticeCard.startError(startError)) }
        if let modelProblem, onFixModel != nil {
            notices.append(AgentNoticeCard.modelProblem(modelProblem, providerName: ProviderDisplay.name(for: provider), models: models))
        }
        if let limit {
            let model = LimitBannerModel(
                limit: limit, accountName: limitAccountName,
                canSwitchAccount: LimitBannerModel.canSwitchAccount(hasHandler: onSwitchAccount != nil, choices: accountChoices),
                now: now, autoResumes: limitAutoResumes)
            if let notice = AgentNoticeCard.limit(model, accounts: accountChoices, offersUsage: usageURL != nil) { notices.append(notice) }
        }
        if let landing = mergeQueue.landing { notices.append(AgentNoticeCard.landing(landing, offersQueue: mergeQueue.onShowQueue != nil, now: now)) }
        return notices.map { NoticeItem($0, perform: perform) }
    }

    private var usageURL: URL? { LimitBannerModel.usageURL(for: provider) }

    private func perform(_ action: String, _ choice: String?) {
        switch action {
        case AgentNoticeCard.checkAgain: checkAgain()
        case AgentNoticeCard.openSettings: recovery.openSettings?()
        case AgentNoticeCard.switchProvider:
            if let target = recovery.offer.targets.first(where: { choice == nil || $0.id.rawValue == choice }) { switchProvider(to: target.id) }
        case AgentNoticeCard.newSession: onNewSession?()
        case AgentNoticeCard.archive: onArchive?()
        case AgentNoticeCard.useDefaultModel: onFixModel?(.useDefault)
        case AgentNoticeCard.pickModel: if let choice { onFixModel?(.pick(choice)) }
        case AgentNoticeCard.usage: if let usageURL { onOpenURL(usageURL) }
        case AgentNoticeCard.switchAccount:
            if let entry = accountChoices.first(where: { $0.id == choice }) { onSwitchAccount?(entry.accountID) }
        case AgentNoticeCard.landingLog: if let landing = mergeQueue.landing { mergeQueue.onLog(landing) }
        case AgentNoticeCard.showQueue: if let landing = mergeQueue.landing { mergeQueue.onShowQueue?(landing) }
        case AgentNoticeCard.landingMenu:
            guard let landing = mergeQueue.landing else { return }
            switch choice {
            case AgentNoticeCard.removeLanding: mergeQueue.onRemove(landing)
            case AgentNoticeCard.keepSession: mergeQueue.onKeepSession(landing)
            default: break
            }
        default: break
        }
    }

    private func checkAgain() {
        guard let checkAgain = recovery.checkAgain else { return }
        let agent = agent
        recovering = ProviderRecoveryState(agent: agent, isChecking: true)
        Task { @MainActor in
            let error = await checkAgain()
            // Still shown: the provider still can't run (the notice goes when it can).
            finish(agent, error ?? String(localized: "Still unavailable.", bundle: #bundle))
        }
    }

    private func switchProvider(to provider: ProviderID) {
        guard let onSwitch = recovery.onSwitch else { return }
        let agent = agent
        recovering = ProviderRecoveryState(agent: agent, isSwitching: true)
        Task { @MainActor in finish(agent, await onSwitch(provider)) }
    }

    /// An answer for an agent no longer the one asked for last is dropped.
    private func finish(_ agent: AgentID, _ result: String?) {
        guard recovering.agent == agent else { return }
        recovering = ProviderRecoveryState(agent: agent, result: result)
    }
}
