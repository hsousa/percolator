import Foundation
import PercolatorProtocol
import PercolatorUI
import Testing

enum BrowserApprovalFixtures {
    static let host = HostID(rawValue: "mac")
    static let first = SessionID(host: host, local: "s1")
    static let second = SessionID(host: host, local: "s2")

    static func request(_ id: String, session: SessionID = first, firstGrant: Bool = false) -> BrowserApprovalRequest {
        BrowserApprovalRequest(
            id: id, sessionID: session, project: "/work/demo", site: "example.com", url: "https://example.com/a", firstGrant: firstGrant
        )
    }
}

@Suite(.timeLimit(.minutes(1))) struct BrowserApprovalPresentationTests {
    typealias A = BrowserApprovalFixtures

    @Test func theOldestRequestOfTheViewedSessionComesFirst() {
        let pending = [A.request("c", session: A.second), A.request("a"), A.request("b")]
        #expect(BrowserApprovalPresentation.choose(pending: pending, current: nil, viewing: A.first, eligible: true) == "a")
        #expect(BrowserApprovalPresentation.choose(pending: pending, current: nil, viewing: A.second, eligible: true) == "c")
    }

    @Test func nothingShowsOverAnotherSheetOrWhenNotViewing() {
        let pending = [A.request("a")]
        #expect(BrowserApprovalPresentation.choose(pending: pending, current: nil, viewing: A.first, eligible: false) == nil)
        #expect(BrowserApprovalPresentation.choose(pending: pending, current: nil, viewing: nil, eligible: true) == nil)
        #expect(BrowserApprovalPresentation.choose(pending: pending, current: nil, viewing: A.second, eligible: true) == nil)
    }

    @Test func aRequestAlreadyPresentedStaysWhileItIsPending() {
        let pending = [A.request("a"), A.request("b")]
        #expect(BrowserApprovalPresentation.choose(pending: pending, current: "b", viewing: A.first, eligible: true) == "b")
        // Even while the window is inactive or something else is up.
        #expect(BrowserApprovalPresentation.choose(pending: pending, current: "b", viewing: nil, eligible: false) == "b")
    }

    @Test func aResolvedRequestGoesAndTheNextOldestFollows() {
        #expect(BrowserApprovalPresentation.choose(pending: [A.request("b")], current: "a", viewing: A.first, eligible: true) == "b")
        #expect(BrowserApprovalPresentation.choose(pending: [], current: "a", viewing: A.first, eligible: true) == nil)
        #expect(BrowserApprovalPresentation.choose(pending: [A.request("b")], current: "a", viewing: A.first, eligible: false) == nil)
    }

    /// #561: a window the daemon doesn't know as the person can't answer (`personRequired`): no sheet, a presented one goes.
    @Test func anUnverifiedWindowPresentsNothing() {
        let pending = [A.request("a")]
        #expect(BrowserApprovalPresentation.choose(pending: pending, current: nil, viewing: A.first, eligible: true, unverified: true) == nil)
        #expect(BrowserApprovalPresentation.choose(pending: pending, current: "a", viewing: A.first, eligible: true, unverified: true) == nil)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserApprovalSheetModelTests {
    typealias A = BrowserApprovalFixtures

    @MainActor final class Rig {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        var answers: [(String, BrowserApprovalAnswer)] = []
        var failure: (any Error)?

        func model(
            _ request: BrowserApprovalRequest = A.request("r1"), hostName: String? = nil, shown: Bool = true
        ) -> BrowserApprovalSheetModel {
            let model = BrowserApprovalSheetModel(
                request: request, sessionName: "feature", hostName: hostName,
                answer: { [unowned self] id, answer in
                    if let failure { throw failure }
                    answers.append((id, answer))
                },
                now: { [unowned self] in clock }
            )
            if shown { model.markShown(at: clock.addingTimeInterval(-BrowserApprovalSheetModel.armDelay)) }
            return model
        }
    }

    @Test func theButtonsArmASecondAfterTheSheetAppears() async {
        let rig = Rig()
        let model = rig.model(shown: false)
        #expect(!model.canAct(now: rig.clock))
        await model.answer(.deny)
        #expect(rig.answers.isEmpty)
        model.markShown()
        #expect(!model.canAct(now: rig.clock.addingTimeInterval(0.9)))
        await model.answer(.deny)
        #expect(rig.answers.isEmpty)
        rig.clock = rig.clock.addingTimeInterval(BrowserApprovalSheetModel.armDelay)
        #expect(model.canAct(now: rig.clock))
        await model.answer(.deny)
        #expect(rig.answers.count == 1)
    }

    @Test func eachPresentationArmsAgain() {
        let rig = Rig()
        let model = rig.model()
        #expect(model.isArmed(now: rig.clock))
        model.markShown()
        #expect(!model.isArmed(now: rig.clock))
    }

    /// The default clock is the real one: a sheet just shown isn't armed yet.
    @Test func theDefaultClockArmsFromNow() {
        let model = BrowserApprovalSheetModel(request: A.request("r1"), sessionName: "feature") { _, _ in }
        model.markShown()
        #expect(!model.canAct(now: Date()))
        #expect(model.canAct(now: Date().addingTimeInterval(BrowserApprovalSheetModel.armDelay + 1)))
    }

    @Test func returnMapsToDeny() {
        #expect(BrowserApprovalSheetModel.returnKeyAnswer == .deny)
    }

    @Test(arguments: [BrowserApprovalAnswer.allow, .allowOnce, .deny])
    func eachAnswerReachesTheStoreWithTheRequestId(_ answer: BrowserApprovalAnswer) async {
        let rig = Rig()
        let model = rig.model(A.request("r9"))
        await model.answer(answer)
        #expect(rig.answers.map(\.0) == ["r9"])
        #expect(rig.answers.map(\.1) == [answer])
        #expect(!model.answerFailed)
        #expect(!model.isWorking)
    }

    @Test func theFirstGrantLineShowsOnlyForAFirstGrant() {
        let rig = Rig()
        #expect(!rig.model(A.request("a")).showsFirstGrantNote)
        #expect(rig.model(A.request("b", firstGrant: true)).showsFirstGrantNote)
        #expect(BrowserApprovalSheetModel.firstGrantLine.contains("ban accounts"))
        #expect(BrowserApprovalSheetModel.consentLine.contains("consent to act"))
    }

    @Test func theTitleNamesTheSessionAndTheSite() {
        #expect(Rig().model().title == "Allow feature to use example.com?")
    }

    /// #547: the agent's prompt keeps the remembered Allow and its wording; a program outside Percolator is named, gets
    /// its own consent line and only Allow-for-this-program (its connection's) or Deny.
    @Test func theAgentsPromptHasNoAskerLineAndOffersTheRememberedAllow() {
        let model = Rig().model()
        #expect(model.askerLine == nil)
        #expect(model.offersRememberedAllow)
        #expect(model.allowOnceTitle == "Allow for this session")
        #expect(model.allowOnceHelp.contains("this session only") && model.allowOnceHelp.contains("Not remembered"))
        #expect(model.consentLine == BrowserApprovalSheetModel.consentLine)
    }

    @Test func anUnverifiedCallersPromptNamesItAndOnlyAllowsItsConnection() {
        var request = A.request("r1")
        request.asker = #"from "curl" on ttys003, outside Percolator"#
        let model = Rig().model(request)
        #expect(model.title == "Allow a program that isn't your agent to use example.com in feature?")
        #expect(model.askerLine == #"Asked from "curl" on ttys003, outside Percolator"#)
        #expect(!model.offersRememberedAllow)
        #expect(model.allowOnceTitle == "Allow for this program")
        #expect(model.allowOnceHelp.contains("until it disconnects") && model.allowOnceHelp.contains("never for the agent"))
        #expect(model.consentLine == BrowserApprovalSheetModel.programConsentLine(hostName: nil))
        #expect(model.consentLine.contains("not your agent"))
        #expect(model.consentLine.contains("a program on this Mac"))
        #expect(model.id == "r1")
    }

    /// #559: the program runs on the asking host; a phone (or a Mac viewing another host) names that host, never "this Mac".
    @Test func aProgramOnAnotherHostIsPlacedOnThatHost() {
        var request = A.request("r1")
        request.asker = #"from "curl" on ttys003, outside Percolator"#
        let model = Rig().model(request, hostName: "Studio")
        #expect(model.consentLine.contains("a program on Studio that Percolator can't vouch for"))
        #expect(!model.consentLine.contains("this Mac"))
        // The agent's own line names no host.
        #expect(Rig().model(hostName: "Studio").consentLine == BrowserApprovalSheetModel.consentLine)
    }

    /// One model per presented request: the arming clock survives the body re-running; another request starts fresh.
    @Test func theModelsKeepThePresentedRequestsModelOnly() {
        let rig = Rig()
        let models = BrowserApprovalModels()
        let first = models.model(for: A.request("a")) { rig.model(A.request("a"), shown: false) }
        #expect(models.model(for: A.request("a")) { rig.model(A.request("a")) } === first)
        let second = models.model(for: A.request("b")) { rig.model(A.request("b")) }
        #expect(second !== first)
        #expect(models.model(for: A.request("a")) { rig.model(A.request("a")) } !== first, "the old model was dropped")
    }

    @Test func notFoundNeedsNothingButOtherFailuresShowALine() async {
        let rig = Rig()
        let model = rig.model()
        rig.failure = ProtocolError(code: .notFound, message: "gone")
        await model.answer(.allow)
        #expect(!model.answerFailed)
        rig.failure = ProtocolError(code: .internalError, message: "boom")
        await model.answer(.allow)
        #expect(model.answerFailed)
        rig.failure = nil
        await model.answer(.allow)
        #expect(!model.answerFailed)
        #expect(rig.answers.count == 1)
    }

    /// #561: `personRequired` is not "Try again": the sheet explains the window isn't verified and stops answering.
    @Test func aPersonRequiredRefusalExplainsAndStopsAnswering() async {
        let rig = Rig()
        let model = rig.model()
        rig.failure = ProtocolError(code: .personRequired, message: "Only the person can answer this, in Percolator")
        await model.answer(.allowOnce)
        #expect(model.notThePerson && !model.answerFailed)
        #expect(!model.canAct(now: rig.clock))
        rig.failure = nil
        await model.answer(.allowOnce)
        #expect(rig.answers.isEmpty, "no retry loop")
    }
}
