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
    /// The answer path for spawn plans (#941, #1069); nil where the host has none.
    var spawnAnswer: (@MainActor (PendingSpawnPlan, SpawnApprovalAnswer) async throws -> Void)?
    /// The merge queue's approval (#1592).
    var mergeAnswer: (@MainActor (PendingMergeConsent, MergeConsentAnswer) async throws -> Void)?
    var mergeDrafts: MergeConsentDrafts?
    /// The card's model for a project an agent asks for (#1732), the surface's own; and its location picker, over the chat.
    var projectModel: (@MainActor (PendingProjectRequest) -> ProjectRequestModel?)?
    var chooseLocation: (@MainActor (LocationPickerModel) -> Void)?
    /// The asking host's name for a remote host.
    var hostName: String?
    /// The spawn/project/merge card (row id) that takes ⌘↩ / ⌘⌫: the oldest, and only while no request waits.
    var shortcutOwner: String?

    /// The spawn plan answer path. No decision mark (#1069): the asking calls were answered at once; the agent hears
    /// the person's answer in a later turn, which its transcript shows.
    func spawnAnswerPath() -> @MainActor (PendingSpawnPlan, SpawnApprovalAnswer) async throws -> Void {
        let answer = spawnAnswer
        return { pending, choice in try await answer?(pending, choice) }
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

/// Pending requests (questions, approvals; #941), spawn approvals and the merge queue's approval are the transcript's last rows on
/// both apps (#984), never pinned over the composer.
extension PendingQuestionInsertion {
    /// The row whose card takes the keys (#941): the oldest spawn, else the oldest project asked for that waits, else the merge queue's, and only when no
    /// request waits (a request's card has them).
    static func shortcutOwner(
        requests: [PermissionRequest], spawns: [PendingSpawnPlan], projects: [PendingProjectRequest] = [], merge: PendingMergeConsent? = nil
    ) -> String? {
        guard requests.isEmpty else { return nil }
        if let spawn = spawns.first { return PendingQuestion(spawn: spawn).id }
        if let project = projects.first(where: \.request.isPending) { return PendingQuestion(project: project).id }
        return merge.map { PendingQuestion(merge: $0).id }
    }
}

/// The live question card as a transcript row: `QuestionBlock` on the session's draft, its keys bound per
/// `PendingShortcuts` (while the oldest pending request is one of its own), between the standard row insets.
struct PendingQuestionRow: View {
    let pending: PendingQuestion
    let host: PendingQuestionHost

    var body: some View {
        switch pending.payload {
        case .questions(let requests):
            let session = host.session
            let draft = session.questionDraftBinding(for: requests)
            QuestionBlock(
                draft: draft,
                isResponding: session.areQuestionsSubmitted || requests.contains { session.respondingTo.contains($0.id) },
                bindsShortcuts: PendingShortcuts.binds(requestIDs: requests.map(\.id), pending: session.pendingRequests,
                                                       composerFocused: host.composerFocused, surfaceHasFocus: host.surfaceHasFocus)
            ) {
                Task { await session.submitQuestions() }
            }
            .simultaneousGesture(TapGesture().onEnded { host.onFocusGained?() })
            // A fresh card once all of the last one's requests went: hover, focus and the measured width never carry over.
            .id(draft.wrappedValue.id)
        case .request(let request): PendingToolApprovalRow(request: request, host: host)
        case .spawn(let pending): PendingSpawnRow(pending: pending, host: host).id(pending.cardKey)
        // Its model is the surface's: the same card as the request changes.
        case .project(let pending): PendingProjectRequestRow(pending: pending, host: host).id(pending.id)
        // A fresh card per request: one that changed is armed again and starts from its own command.
        case .merge(let pending): PendingMergeConsentRow(pending: pending, host: host).id(pending.id)
        }
    }
}
