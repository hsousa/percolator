import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #699: the card an agent's `session.spawn` raises: Allow / Deny.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SpawnApprovalModelTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func request() -> SpawnApprovalRequest {
        SpawnApprovalRequest(
            id: "r", sessionID: session, sessionName: "epic", promptExcerpt: "fix it", workspace: "a new worktree off the default branch",
            expiresAt: Date(timeIntervalSince1970: 60)
        )
    }

    private final class Sent: @unchecked Sendable {
        var answers: [SpawnApprovalAnswer] = []
        var failure: (any Error)?
    }

    private func model(_ request: SpawnApprovalRequest, sent: Sent = Sent()) -> SpawnApprovalModel {
        let model = SpawnApprovalModel(request: request, hostName: nil) { _, answer in
            sent.answers.append(answer)
            if let failure = sent.failure { throw failure }
        }
        model.arm()
        return model
    }

    @Test func eachButtonSendsItsAnswer() async {
        let sent = Sent()
        let model = model(request(), sent: sent)
        await model.answer(.allow)
        await model.answer(.deny)
        #expect(sent.answers == [.allow, .deny])
    }

    @Test func nothingIsSentBeforeTheCardIsArmed() async {
        let sent = Sent()
        let model = SpawnApprovalModel(request: request(), hostName: nil) { _, answer in sent.answers.append(answer) }
        #expect(!model.canAct)
        await model.answer(.allow)
        #expect(sent.answers.isEmpty)
        model.arm()
        #expect(model.canAct)
    }

    @Test func aTitleNamesTheSessionAndAHostLineOnlyForARemoteHost() {
        #expect(model(request()).hostLine == nil)
        let remote = SpawnApprovalModel(request: request(), hostName: "Studio") { _, _ in }
        #expect(remote.hostLine?.contains("Studio") == true)
        #expect(model(request()).title.contains("epic"))
    }

    @Test func notFoundNeedsNothing() async {
        let sent = Sent()
        sent.failure = ProtocolError(code: .notFound, message: "gone")
        let model = model(request(), sent: sent)
        await model.answer(.allow)
        #expect(!model.answerFailed && !model.notThePerson && !model.isWorking)
    }

    @Test func aRefusalAsNotThePersonStopsAnswering() async {
        let sent = Sent()
        sent.failure = ProtocolError(code: .personRequired, message: "no")
        let model = model(request(), sent: sent)
        await model.answer(.allow)
        #expect(model.notThePerson)
        #expect(!model.canAct)
    }

    @Test func anyOtherFailureShowsOneLineAndAllowsARetry() async {
        let sent = Sent()
        sent.failure = ProtocolError(code: .internalError, message: "boom")
        let model = model(request(), sent: sent)
        await model.answer(.allow)
        #expect(model.answerFailed)
        #expect(model.canAct)
        sent.failure = nil
        await model.answer(.allow)
        #expect(!model.answerFailed)
    }
}
