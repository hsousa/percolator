import Foundation
import PercolatorClient
import PercolatorProtocol

/// What an agent's surface shows and does about its session's work in the merge queue (#1592). Empty by default: the host has
/// no merge queue.
public struct AgentMergeQueue {
    public var landing: SessionLanding?
    /// The approval that holds this session's submission back; a card only with `onAnswer`.
    public var consent: PendingMergeConsent?
    public var onAnswer: (@MainActor (PendingMergeConsent, MergeConsentAnswer) async throws -> Void)?
    /// What was typed on the card (`DaemonStore.mergeConsentDrafts`).
    public var drafts: MergeConsentDrafts?
    public var onLog: @MainActor (SessionLanding) -> Void
    public var onRemove: @MainActor (SessionLanding) -> Void
    /// Takes Archive When Landed back.
    public var onKeepSession: @MainActor (SessionLanding) -> Void

    public init(
        landing: SessionLanding? = nil, consent: PendingMergeConsent? = nil,
        onAnswer: (@MainActor (PendingMergeConsent, MergeConsentAnswer) async throws -> Void)? = nil, drafts: MergeConsentDrafts? = nil,
        onLog: @escaping @MainActor (SessionLanding) -> Void = { _ in }, onRemove: @escaping @MainActor (SessionLanding) -> Void = { _ in },
        onKeepSession: @escaping @MainActor (SessionLanding) -> Void = { _ in }
    ) {
        self.landing = landing
        self.consent = consent
        self.onAnswer = onAnswer
        self.drafts = drafts
        self.onLog = onLog
        self.onRemove = onRemove
        self.onKeepSession = onKeepSession
    }

    var shownConsent: PendingMergeConsent? { onAnswer == nil ? nil : consent }
}

extension AgentNoticeCard {
    /// The session's work in the merge queue: one line, its log, and a menu while something in it applies.
    static func landing(_ landing: SessionLanding, now: Date) -> Notice {
        var actions: [Notice.Action] = []
        if landing.hasLog { actions.append(.init(id: landingLog, title: String(localized: "Log", bundle: #bundle))) }
        var choices: [Notice.Action.Choice] = []
        if landing.archivesSession {
            choices.append(.init(id: keepSession, value: keepSession, title: String(localized: "Don't Archive When Landed", bundle: #bundle)))
        }
        if landing.canRemove {
            choices.append(.init(
                id: removeLanding, value: removeLanding, title: String(localized: "Remove from Queue", bundle: #bundle), isDestructive: true))
        }
        if !choices.isEmpty {
            actions.append(.init(
                id: landingMenu, title: String(localized: "Merge Queue Actions", bundle: #bundle), symbol: "ellipsis", choices: choices))
        }
        return Notice(
            .mergeQueue, .info, symbol: LandingGlyph.symbol, symbolTint: landing.isRunning ? .success : .secondary,
            title: MergeQueueWords.line(landing, now: now), titleID: "merge-queue-line", actions: actions)
    }

    static let landingLog = "merge-queue-line-log"
    static let landingMenu = "merge-queue-line-menu"
    static let removeLanding = "merge-queue-line-remove"
    static let keepSession = "merge-queue-line-keep-session"
}
