import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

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
    /// Shows the project page with the queue, where it is resumed; nil: the host can't.
    public var onShowQueue: (@MainActor (SessionLanding) -> Void)?
    /// Opens a transcript card's details (#1607): its log while kept, else what the card says; nil: the host can't.
    public var onLanding: (@MainActor (LandingSummary) -> Void)?
    /// Archives the session from its latest landed card (#1632); nil: the host can't, or the session is archived.
    public var onArchive: (@MainActor () -> Void)?
    /// Takes Archive When Landed back.
    public var onKeepSession: @MainActor (SessionLanding) -> Void

    public init(
        landing: SessionLanding? = nil, consent: PendingMergeConsent? = nil,
        onAnswer: (@MainActor (PendingMergeConsent, MergeConsentAnswer) async throws -> Void)? = nil, drafts: MergeConsentDrafts? = nil,
        onLog: @escaping @MainActor (SessionLanding) -> Void = { _ in }, onRemove: @escaping @MainActor (SessionLanding) -> Void = { _ in },
        onKeepSession: @escaping @MainActor (SessionLanding) -> Void = { _ in }, onShowQueue: (@MainActor (SessionLanding) -> Void)? = nil,
        onLanding: (@MainActor (LandingSummary) -> Void)? = nil, onArchive: (@MainActor () -> Void)? = nil
    ) {
        self.landing = landing
        self.consent = consent
        self.onAnswer = onAnswer
        self.drafts = drafts
        self.onLog = onLog
        self.onRemove = onRemove
        self.onKeepSession = onKeepSession
        self.onShowQueue = onShowQueue
        self.onLanding = onLanding
        self.onArchive = onArchive
    }

    /// What the latest landed card's Archive Session does: none while other work of the session is in the queue.
    var archiveLanded: (@MainActor () -> Void)? { landing == nil ? onArchive : nil }

    var shownConsent: PendingMergeConsent? { onAnswer == nil ? nil : consent }
}

/// Opens a landing's details from its card; nil where the host can't. A plain key as `OpenTaskKey`.
private struct OpenLandingKey: EnvironmentKey {
    static var defaultValue: ((LandingSummary) -> Void)? { nil }
}

/// Archives the session from its latest landed card; nil where it isn't offered.
private struct ArchiveLandedKey: EnvironmentKey {
    static var defaultValue: (@MainActor () -> Void)? { nil }
}

/// The card that offers Archive Session (#1632): the conversation's latest landing, by its row.
struct LandingArchive {
    let row: String
    let perform: @MainActor () -> Void
}

extension EnvironmentValues {
    var archiveLanded: (@MainActor () -> Void)? {
        get { self[ArchiveLandedKey.self] }
        set { self[ArchiveLandedKey.self] = newValue }
    }

    var openLanding: ((LandingSummary) -> Void)? {
        get { self[OpenLandingKey.self] }
        set { self[OpenLandingKey.self] = newValue }
    }
}

extension AgentNoticeCard {
    /// The session's work in the merge queue: one line, one button (its details, or the way to a queue that stands still) and a
    /// menu while something in it applies. Orange once the person must act.
    static func landing(_ landing: SessionLanding, offersQueue: Bool = true, now: Date) -> Notice {
        var actions: [Notice.Action] = []
        if landing.isPaused, landing.phase != .needsApproval, offersQueue {
            actions.append(.init(id: showQueue, title: String(localized: "Show Queue", bundle: #bundle)))
        } else if landing.hasLog { actions.append(.init(id: landingLog, title: String(localized: "Details", bundle: #bundle))) }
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
                id: landingMenu, title: String(localized: "Merge Queue Actions", bundle: #bundle), symbol: "ellipsis", choices: choices,
                notes: MergeQueueWords.keepWorking))
        }
        let asks = landing.phase == .needsApproval
        let needsPerson = asks || landing.pause?.isProblem == true
        return Notice(
            .mergeQueue, needsPerson ? .warning : .info, symbol: asks ? "exclamationmark.circle.fill" : needsPerson ? nil : LandingGlyph.symbol,
            symbolTint: needsPerson ? nil : landing.isRunning ? .success : .secondary, symbolLabel: String(localized: "Merge queue", bundle: #bundle),
            title: MergeQueueWords.line(landing, now: now), titleID: "merge-queue-line", actions: actions)
    }

    static let landingLog = "merge-queue-line-log"
    static let showQueue = "merge-queue-line-show-queue"
    static let landingMenu = "merge-queue-line-menu"
    static let removeLanding = "merge-queue-line-remove"
    static let keepSession = "merge-queue-line-keep-session"
}
