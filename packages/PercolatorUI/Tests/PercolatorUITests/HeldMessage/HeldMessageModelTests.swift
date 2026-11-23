import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorUI

/// #701: a held message between sessions waits for the person's Release or Drop; the buttons arm after a delay.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HeldMessageModelTests {
    private static let message = HeldSessionMessage(
        id: "m1", from: SessionID(host: HostID(rawValue: "h"), local: "a"), fromName: "epic",
        to: SessionID(host: HostID(rawValue: "h"), local: "b"), toName: "fix-a", excerpt: "do it", reason: "too deep"
    )

    private final class Recorder: @unchecked Sendable {
        var answers: [(String, Bool)] = []
        var failure: (any Error)?
    }

    private func model(_ recorder: Recorder, hostName: String? = nil) -> HeldMessageModel {
        HeldMessageModel(message: Self.message, hostName: hostName) { id, release in
            recorder.answers.append((id, release))
            if let failure = recorder.failure { throw failure }
        }
    }

    @Test func buttonsDoNothingUntilArmed() async {
        let recorder = Recorder()
        let model = model(recorder)
        await model.answer(release: true)
        #expect(recorder.answers.isEmpty)
        model.arm()
        await model.answer(release: true)
        #expect(recorder.answers.count == 1 && recorder.answers[0] == ("m1", true))
    }

    @Test func dropSendsReleaseFalse() async {
        let recorder = Recorder()
        let model = model(recorder)
        model.arm()
        await model.answer(release: false)
        #expect(recorder.answers[0] == ("m1", false))
    }

    @Test func notFoundNeedsNothing() async {
        let recorder = Recorder()
        recorder.failure = ProtocolError(code: .notFound, message: "gone")
        let model = model(recorder)
        model.arm()
        await model.answer(release: true)
        #expect(!model.answerFailed && !model.notThePerson)
    }

    @Test func aRefusalAsNotThePersonDisablesTheButtons() async {
        let recorder = Recorder()
        recorder.failure = ProtocolError(code: .personRequired, message: "no")
        let model = model(recorder)
        model.arm()
        await model.answer(release: true)
        #expect(model.notThePerson && !model.canAct)
    }

    @Test func anyOtherFailureShowsTheRetryLineAndStaysActionable() async {
        let recorder = Recorder()
        recorder.failure = ProtocolError(code: .internalError, message: "boom")
        let model = model(recorder)
        model.arm()
        await model.answer(release: true)
        #expect(model.answerFailed && model.canAct)
    }

    @Test func theTitleNamesBothSessionsAndARemoteHostIsNamed() {
        let local = model(Recorder())
        #expect(local.title.contains("epic") && local.title.contains("fix-a"))
        #expect(local.hostLine == nil)
        #expect(model(Recorder(), hostName: "Studio").hostLine?.contains("Studio") == true)
    }
}
