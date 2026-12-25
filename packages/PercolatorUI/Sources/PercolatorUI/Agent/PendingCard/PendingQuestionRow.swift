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
    /// Answer paths for spawn plans and held messages (#941, #1069); nil where the host has none.
    var spawnAnswer: (@MainActor (PendingSpawnPlan, SpawnApprovalAnswer) async throws -> Void)?
    var heldAnswer: (@MainActor (String, Bool) async throws -> Void)?
    /// The merge queue's approval (#1592).
    var mergeAnswer: (@MainActor (PendingMergeConsent, MergeConsentAnswer) async throws -> Void)?
    var mergeDrafts: MergeConsentDrafts?
    /// The asking host's name for a remote host.
    var hostName: String?
    /// The spawn/merge/held card (row id) that takes ⌘↩ / ⌘⌫: the oldest, and only while no request waits.
    var shortcutOwner: String?

    /// The spawn plan answer path. No decision mark (#1069): the asking calls were answered at once; the agent hears
    /// the person's answer in a later turn, which its transcript shows.
    func spawnAnswerPath() -> @MainActor (PendingSpawnPlan, SpawnApprovalAnswer) async throws -> Void {
        let answer = spawnAnswer
        return { pending, choice in try await answer?(pending, choice) }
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
            && lhs.hostName == rhs.hostName && lhs.shortcutOwner == rhs.shortcutOwner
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

/// Pending requests (questions, approvals; #941), spawn approvals and held messages are the transcript's last rows on
/// both apps (#984), never pinned over the composer.
extension PendingQuestionInsertion {
    /// The spawn/held row whose card takes the keys (#941): the oldest spawn, else the merge queue's, else the oldest held message, and only when no
    /// request waits (a request's card has them).
    static func shortcutOwner(requests: [PermissionRequest], spawns: [PendingSpawnPlan], merge: PendingMergeConsent? = nil,
                              held: [HeldSessionMessage]) -> String? {
        guard requests.isEmpty else { return nil }
        if let spawn = spawns.first { return PendingQuestion(spawn: spawn).id }
        if let merge { return PendingQuestion(merge: merge).id }
        return held.first.map { PendingQuestion(held: $0).id }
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
            // A fresh card per request: hover, focus and the measured width never carry over.
            .id(request.id)
        case .request(let request): PendingToolApprovalRow(request: request, host: host)
        case .spawn(let pending): PendingSpawnRow(pending: pending, host: host).id(pending.cardKey)
        // A fresh card per request: one that changed is armed again and starts from its own command.
        case .merge(let pending): PendingMergeConsentRow(pending: pending, host: host).id(pending.id)
        case .held(let message): PendingHeldRow(message: message, host: host)
        }
    }
}
