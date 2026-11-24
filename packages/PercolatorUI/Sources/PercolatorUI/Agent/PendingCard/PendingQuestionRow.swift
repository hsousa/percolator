import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a pending question row needs from its surface (#939): the session (its drafts, what is being sent, respond)
/// and whether the surface may give the card its keys. Through the environment to the transcript (the Mac table hosts
/// the row: `TranscriptPendingQuestionCell`).
struct PendingQuestionHost: Equatable {
    let session: AgentSession
    let composerFocused: Bool
    let surfaceHasFocus: Bool
    /// A click on the card chooses this surface, so its keys bind (as a click in the composer does).
    var onFocusGained: (() -> Void)?
    /// Answer paths for spawn approvals and held messages (#941); nil where the host has none.
    var spawnAnswer: (@MainActor (String, SpawnApprovalAnswer) async throws -> Void)?
    var heldAnswer: (@MainActor (String, Bool) async throws -> Void)?
    /// The host's spawn budget total (ADR 0023), named on a spawn card.
    var spawnBudget = SpawnBudget.defaultMax
    /// The asking host's name for a remote host.
    var hostName: String?
    /// The spawn/held card (row id) that takes ⌘↩ / ⌘⌫: the oldest, and only while no request waits.
    var shortcutOwner: String?

    /// The spawn answer path, recording the person's answer on the asking session's call once the daemon took it (#941).
    func recordingSpawn() -> @MainActor (String, SpawnApprovalAnswer) async throws -> Void {
        let session = session, answer = spawnAnswer
        return { id, choice in
            try await answer?(id, choice)
            session.recordSpawnDecision(allowed: choice == .allow)
        }
    }

    /// The held-message answer path, recording the answer the same way.
    func recordingHeld() -> @MainActor (String, Bool) async throws -> Void {
        let session = session, answer = heldAnswer
        return { id, release in
            try await answer?(id, release)
            session.recordHeldDecision(released: release)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.composerFocused == rhs.composerFocused && lhs.surfaceHasFocus == rhs.surfaceHasFocus
            && lhs.spawnBudget == rhs.spawnBudget && lhs.hostName == rhs.hostName && lhs.shortcutOwner == rhs.shortcutOwner
    }
}

/// A plain key rather than `@Entry`, which warns about closures (as `OpenTaskKey`).
private struct PendingQuestionHostKey: EnvironmentKey {
    static var defaultValue: PendingQuestionHost? { nil }
}

extension EnvironmentValues {
    var pendingQuestionHost: PendingQuestionHost? {
        get { self[PendingQuestionHostKey.self] }
        set { self[PendingQuestionHostKey.self] = newValue }
    }
}

extension PendingQuestionInsertion {
    /// Pending requests (questions, approvals; #941) are transcript rows on the Mac; iOS keeps them pinned over the composer
    /// until #438.
    static var inTranscript: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// The requests that stay pinned over the composer: none where they are rows.
    static func pinned(_ requests: [PermissionRequest]) -> [PermissionRequest] {
        inTranscript ? [] : requests
    }

    /// The spawn approvals and held messages that become rows (Mac only: iOS keeps its own placements).
    static func inRows<T>(_ items: [T]) -> [T] { inTranscript ? items : [] }

    /// The spawn/held row whose card takes the keys (#941): the oldest spawn, else the oldest held message, and only when no
    /// request waits (a request's card has them).
    static func shortcutOwner(requests: [PermissionRequest], spawns: [SpawnApprovalRequest], held: [HeldSessionMessage]) -> String? {
        guard requests.isEmpty else { return nil }
        if let spawn = spawns.first { return PendingQuestion(spawn: spawn).id }
        return held.first.map { PendingQuestion(held: $0).id }
    }

    /// The requests that become transcript rows.
    static func inRows(_ requests: [PermissionRequest]) -> [PermissionRequest] {
        inTranscript ? requests : []
    }
}

/// The live question card as a transcript row: `QuestionBlock` on the session's draft, its keys bound per
/// `PendingShortcuts` (the oldest pending request only), between the standard row insets.
struct PendingQuestionRow: View {
    let pending: PendingQuestion
    let host: PendingQuestionHost

    var body: some View {
        switch pending.payload {
        case .request(let request) where request.questions?.isEmpty == false:
            let session = host.session
            QuestionBlock(
                request: request, draft: session.questionDraftBinding(for: request),
                isResponding: session.respondingTo.contains(request.id),
                bindsShortcuts: PendingShortcuts.binds(requestID: request.id, pending: session.pendingRequests,
                                                       composerFocused: host.composerFocused, surfaceHasFocus: host.surfaceHasFocus)
            ) { decision in
                Task { await session.respond(to: request.id, decision: decision) }
            }
            .simultaneousGesture(TapGesture().onEnded { host.onFocusGained?() })
            .padding(.vertical, TranscriptRowInsets.standard)
            // A fresh card per request: hover, focus and the measured width never carry over.
            .id(request.id)
        case .request(let request): PendingToolApprovalRow(request: request, host: host)
        case .spawn(let request): PendingSpawnRow(request: request, host: host)
        case .held(let message): PendingHeldRow(message: message, host: host)
        }
    }
}
