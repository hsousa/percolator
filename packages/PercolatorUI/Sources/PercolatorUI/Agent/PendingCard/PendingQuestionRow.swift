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

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.composerFocused == rhs.composerFocused && lhs.surfaceHasFocus == rhs.surfaceHasFocus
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
    /// Pending questions are transcript rows on the Mac; iOS keeps them pinned over the composer until #438.
    static var inTranscript: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// The requests that stay pinned over the composer: approvals; questions too where they aren't rows.
    static func pinned(_ requests: [PermissionRequest]) -> [PermissionRequest] {
        inTranscript ? requests.filter { $0.questions?.isEmpty != false } : requests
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
        let session = host.session
        let request = pending.request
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
    }
}
