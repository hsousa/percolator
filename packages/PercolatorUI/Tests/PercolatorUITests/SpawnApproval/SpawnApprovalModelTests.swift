import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #699: the card an agent's `session.spawn` raises: Allow once / Allow up to N, M at a time / Deny.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SpawnApprovalModelTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func request(max: Int = 5, concurrent: Int = 2) -> SpawnApprovalRequest {
        SpawnApprovalRequest(
            id: "r", sessionID: session, sessionName: "epic", promptExcerpt: "fix it", workspace: "a new worktree off the default branch",
            expiresAt: Date(timeIntervalSince1970: 60), suggestedMax: max, suggestedMaxConcurrent: concurrent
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

    @Test func theBudgetStartsAtTheDaemonsSuggestion() {
        let model = model(request(max: 5, concurrent: 2))
        #expect(model.max == 5 && model.maxConcurrent == 2)
    }

    @Test func theConcurrencyNeverExceedsTheTotal() {
        let model = model(request(max: 5, concurrent: 2))
        model.maxConcurrent = 4
        model.max = 3
        #expect(model.maxConcurrent == 3)
        model.maxConcurrent = 9
        #expect(model.maxConcurrent == 3)
    }

    @Test func bothFiguresStayInTheAllowedRange() {
        let model = model(request())
        model.max = 0
        #expect(model.max == 1)
        model.max = SpawnBudget.ceiling + 10
        #expect(model.max == SpawnBudget.ceiling)
        model.maxConcurrent = -4
        #expect(model.maxConcurrent == 1)
    }

    @Test func aSuggestionOutsideTheRangeIsClamped() {
        let model = model(request(max: 500, concurrent: 0))
        #expect(model.max == SpawnBudget.ceiling && model.maxConcurrent == 1)
    }

    @Test func eachButtonSendsItsAnswer() async {
        let sent = Sent()
        let model = model(request(max: 4, concurrent: 2), sent: sent)
        await model.answer(.once)
        await model.answer(.budget)
        await model.answer(.deny)
        #expect(sent.answers == [.allowOnce, .allowBudget(max: 4, maxConcurrent: 2), .deny])
    }

    @Test func nothingIsSentBeforeTheCardIsArmed() async {
        let sent = Sent()
        let model = SpawnApprovalModel(request: request(), hostName: nil) { _, answer in sent.answers.append(answer) }
        #expect(!model.canAct)
        await model.answer(.once)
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
        await model.answer(.once)
        #expect(!model.answerFailed && !model.notThePerson && !model.isWorking)
    }

    @Test func aRefusalAsNotThePersonStopsAnswering() async {
        let sent = Sent()
        sent.failure = ProtocolError(code: .personRequired, message: "no")
        let model = model(request(), sent: sent)
        await model.answer(.once)
        #expect(model.notThePerson)
        #expect(!model.canAct)
    }

    @Test func anyOtherFailureShowsOneLineAndAllowsARetry() async {
        let sent = Sent()
        sent.failure = ProtocolError(code: .internalError, message: "boom")
        let model = model(request(), sent: sent)
        await model.answer(.once)
        #expect(model.answerFailed)
        #expect(model.canAct)
        sent.failure = nil
        await model.answer(.once)
        #expect(!model.answerFailed)
    }
}
