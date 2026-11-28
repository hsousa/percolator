import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The live tool approval as a transcript row (#941): `PendingApprovalCard` on the session's request, keys per
/// `PendingShortcuts` (the oldest pending request only).
struct PendingToolApprovalRow: View {
    let request: PermissionRequest
    let host: PendingQuestionHost
    @State private var summary = ApprovalSummary.Memo()

    var body: some View {
        let session = host.session
        PendingApprovalCard(
            content: .tool(request, summary: summary.display(for: request)),
            canAct: !session.respondingTo.contains(request.id),
            bindsShortcuts: PendingShortcuts.binds(requestID: request.id, pending: session.pendingRequests,
                                                   composerFocused: host.composerFocused, surfaceHasFocus: host.surfaceHasFocus),
            deny: { Task { await session.respond(to: request.id, decision: .deny(message: nil)) } },
            allow: { Task { await session.respond(to: request.id, decision: .allow) } }
        )
        .simultaneousGesture(TapGesture().onEnded { host.onFocusGained?() })
        .padding(.vertical, TranscriptRowInsets.standard)
        .id(request.id)
    }
}

/// A spawn plan as a transcript row (#941, #1069, ADR 0032): Deny | Allow N, armed after `SpawnApprovalModel.armDelay`.
struct PendingSpawnRow: View {
    let pending: PendingSpawnPlan
    let host: PendingQuestionHost
    @State private var model: SpawnApprovalModel

    init(pending: PendingSpawnPlan, host: PendingQuestionHost) {
        self.pending = pending
        self.host = host
        _model = State(initialValue: SpawnApprovalModel(pending: pending, hostName: host.hostName, answer: host.spawnAnswerPath()))
    }

    var body: some View {
        PendingApprovalCard(
            content: .spawn(model),
            canAct: model.canAct,
            bindsShortcuts: host.shortcutOwner == PendingQuestion(spawn: pending).id && host.surfaceHasFocus && !host.composerFocused,
            notice: model.notThePerson ? SpawnApprovalModel.notThePersonLine
                : model.answerFailed ? String(localized: "Couldn't send your answer. Try again.", bundle: #bundle) : nil,
            deny: { Task { await model.answer(.deny) } },
            allow: { Task { await model.answer(.allow) } }
        )
        .task {
            try? await Task.sleep(for: SpawnApprovalModel.armDelay)
            model.arm()
        }
        .simultaneousGesture(TapGesture().onEnded { host.onFocusGained?() })
        .padding(.vertical, TranscriptRowInsets.standard)
    }
}

/// A held message as a transcript row (#941): Drop | Release, armed after `HeldMessageModel.armDelay`.
struct PendingHeldRow: View {
    let message: HeldSessionMessage
    let host: PendingQuestionHost
    @State private var model: HeldMessageModel

    init(message: HeldSessionMessage, host: PendingQuestionHost) {
        self.message = message
        self.host = host
        _model = State(initialValue: HeldMessageModel(message: message, hostName: host.hostName, answer: host.recordingHeld()))
    }

    var body: some View {
        PendingApprovalCard(
            content: .held(message),
            canAct: model.canAct,
            bindsShortcuts: host.shortcutOwner == PendingQuestion(held: message).id && host.surfaceHasFocus && !host.composerFocused,
            notice: model.notThePerson ? HeldMessageModel.notThePersonLine
                : model.answerFailed ? String(localized: "Couldn't send your answer. Try again.", bundle: #bundle) : nil,
            deny: { Task { await model.answer(release: false) } },
            allow: { Task { await model.answer(release: true) } }
        )
        .task {
            try? await Task.sleep(for: HeldMessageModel.armDelay)
            model.arm()
        }
        .simultaneousGesture(TapGesture().onEnded { host.onFocusGained?() })
        .padding(.vertical, TranscriptRowInsets.standard)
        .id(message.id)
    }
}
