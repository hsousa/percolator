import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing

enum PersonApprovalFixtures {
    static func request(_ id: String, provenance: String? = nil) -> PersonApprovalRequest {
        PersonApprovalRequest(
            id: id, summary: "Change remote access", origin: "from a program on this Mac, outside the Percolator app",
            provenance: provenance, expiresAt: Date(timeIntervalSince1970: 2_000_000))
    }
}

@Suite(.timeLimit(.minutes(1))) struct PersonApprovalPresentationTests {
    typealias A = PersonApprovalFixtures

    @Test func theActiveEligibleWindowPresentsTheOldestRequest() {
        let pending = [A.request("a"), A.request("b")]
        #expect(PersonApprovalPresentation.choose(pending: pending, current: nil, active: true, eligible: true) == "a")
    }

    @Test func nothingShowsInAnInactiveWindowOrOverAnotherSheet() {
        let pending = [A.request("a")]
        #expect(PersonApprovalPresentation.choose(pending: pending, current: nil, active: false, eligible: true) == nil)
        #expect(PersonApprovalPresentation.choose(pending: pending, current: nil, active: true, eligible: false) == nil)
        #expect(PersonApprovalPresentation.choose(pending: [], current: nil, active: true, eligible: true) == nil)
    }

    @Test func aPresentedRequestStaysWhileItIsPendingWhateverElseComesUp() {
        let pending = [A.request("a"), A.request("b")]
        #expect(PersonApprovalPresentation.choose(pending: pending, current: "b", active: false, eligible: false) == "b")
    }

    @Test func aRequestAnotherWindowPresentsIsSkipped() {
        let pending = [A.request("a"), A.request("b")]
        #expect(PersonApprovalPresentation.choose(pending: pending, current: nil, active: true, eligible: true, elsewhere: ["a"]) == "b")
        #expect(PersonApprovalPresentation.choose(pending: pending, current: nil, active: true, eligible: true, elsewhere: ["a", "b"]) == nil)
    }

    @Test func aResolvedRequestGoesAndTheNextFollowsOnlyWhenTheWindowMayPresent() {
        #expect(PersonApprovalPresentation.choose(pending: [A.request("b")], current: "a", active: true, eligible: true) == "b")
        #expect(PersonApprovalPresentation.choose(pending: [A.request("b")], current: "a", active: false, eligible: true) == nil)
        #expect(PersonApprovalPresentation.choose(pending: [], current: "a", active: true, eligible: true) == nil)
    }

    /// #561: a window the daemon doesn't know as the person can't answer: nothing presents, a presented one goes.
    @Test func anUnverifiedWindowPresentsNothing() {
        let pending = [A.request("a")]
        #expect(PersonApprovalPresentation.choose(pending: pending, current: nil, active: true, eligible: true, unverified: true) == nil)
        #expect(PersonApprovalPresentation.choose(pending: pending, current: "a", active: true, eligible: true, unverified: true) == nil)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PersonApprovalSheetModelTests {
    typealias A = PersonApprovalFixtures

    @MainActor final class Rig {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        var answers: [(String, Bool)] = []
        var failure: (any Error)?

        func model(_ request: PersonApprovalRequest = A.request("r1"), hostName: String? = nil, shown: Bool = true)
            -> PersonApprovalSheetModel {
            let model = PersonApprovalSheetModel(
                request: request, hostName: hostName,
                answer: { [unowned self] id, allow in
                    if let failure { throw failure }
                    answers.append((id, allow))
                },
                now: { [unowned self] in clock }
            )
            if shown { model.markShown(at: clock.addingTimeInterval(-PersonApprovalSheetModel.armDelay)) }
            return model
        }
    }

    @Test func theButtonsArmASecondAfterEachAppearance() async {
        let rig = Rig()
        let model = rig.model(shown: false)
        #expect(!model.canAct(now: rig.clock))
        await model.answer(allow: true)
        #expect(rig.answers.isEmpty)
        model.markShown()
        #expect(!model.canAct(now: rig.clock.addingTimeInterval(0.9)))
        await model.answer(allow: true)
        #expect(rig.answers.isEmpty)
        rig.clock = rig.clock.addingTimeInterval(PersonApprovalSheetModel.armDelay)
        #expect(model.canAct(now: rig.clock))
        // Appearing again (another window, back from behind a sheet) arms again.
        model.markShown()
        #expect(!model.canAct(now: rig.clock))
    }

    @Test func theDefaultClockIsTheWallClock() {
        let model = PersonApprovalSheetModel(request: A.request("r1"), hostName: nil) { _, _ in }
        let before = Date()
        model.markShown()
        #expect(model.shownAt.map { $0 >= before && $0 <= Date() } == true)
    }

    /// iOS presents it by `.sheet(item:)` (#1141): one identity per request.
    @Test func theModelIsIdentifiedByItsRequest() {
        let rig = Rig()
        #expect(rig.model(A.request("r1")).id == "r1")
        #expect(rig.model(A.request("r2")).id == "r2")
    }

    @Test func returnDenies() {
        #expect(!PersonApprovalSheetModel.returnKeyAllows)
    }

    @Test func anArmedAnswerIsSent() async {
        let rig = Rig()
        let model = rig.model()
        await model.answer(allow: false)
        #expect(rig.answers.map(\.0) == ["r1"] && rig.answers.map(\.1) == [false])
        #expect(!model.answerFailed && !model.isWorking)
    }

    @Test func notFoundIsQuietAndAnyOtherFailureShowsOneLine() async {
        let rig = Rig()
        let model = rig.model()
        rig.failure = ProtocolError(code: .notFound, message: "gone")
        await model.answer(allow: true)
        #expect(!model.answerFailed)
        rig.failure = ProtocolError(code: .internalError, message: "down")
        await model.answer(allow: true)
        #expect(model.answerFailed)
        rig.failure = nil
        await model.answer(allow: true)
        #expect(!model.answerFailed)
    }

    /// #561: `personRequired` isn't "try again": the sheet explains the window isn't verified and stops answering.
    @Test func aPersonRequiredRefusalExplainsAndStopsAnswering() async {
        let rig = Rig()
        let model = rig.model()
        rig.failure = ProtocolError(code: .personRequired, message: "Only the person can answer this, in Percolator")
        await model.answer(allow: true)
        #expect(model.notThePerson && !model.answerFailed)
        #expect(!model.canAct(now: rig.clock))
        rig.failure = nil
        await model.answer(allow: true)
        #expect(rig.answers.isEmpty, "no retry loop")
        #expect(PersonApprovalSheetModel.notThePersonLine == PersonVerification.refusal)
    }

    @Test func theWordingCarriesTheSummaryOriginProvenanceAndRemoteHost() {
        let rig = Rig()
        let local = rig.model(A.request("r1"))
        #expect(local.title == "Change remote access?")
        #expect(local.originLine == "Asked from a program on this Mac, outside the Percolator app.")
        #expect(local.hostLine == nil)
        let remote = rig.model(A.request("r2", provenance: ", after typing from a paired device"), hostName: "Studio")
        #expect(remote.originLine == "Asked from a program on this Mac, outside the Percolator app, after typing from a paired device.")
        #expect(remote.hostLine == "On Studio")
    }
}
