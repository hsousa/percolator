import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct NotificationEventTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/", isGitRepository: false)
    static let agent = AgentID(host: host, local: "a")
    static let resets = Date(timeIntervalSince1970: 5_000)

    static func session(_ local: String = "s", name: String = "main", pending: PendingRequestSummary? = nil, exit: AgentExit? = nil) -> Session {
        var agent = Agent(id: Self.agent, conversationID: nil, previousConversationIDs: [], lastExit: exit)
        agent.pendingRequest = pending
        return Session(
            id: SessionID(host: host, local: local), projectID: project.id, name: name, workspace: .root, status: .idle,
            agents: [agent], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    }

    static func event(
        _ kind: NotificationKind, session: String = "s", approval: HostNotificationApproval? = nil, limitKind: AgentLimit.Kind? = nil,
        resetsAt: Date? = nil
    ) -> HostNotification {
        HostNotification(
            id: "n1", sessionID: SessionID(host: host, local: session), kind: kind, approval: approval, limitKind: limitKind, resetsAt: resetsAt)
    }

    private func map(_ event: HostNotification, _ sessions: [Session], projects: [Project] = [project]) -> SessionNotification? {
        NotificationEvent.map(event, sessions: Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) }), projects: projects)
    }

    @Test(arguments: [
        (NotificationKind.reportedDone, SessionNotification.Kind.reportedDone),
        (.reportedBlocked, .reportedBlocked), (.reportedFailed, .reportedFailed), (.reportedHandoff, .reportedHandoff),
        (.mergeQueueConsent, .mergeQueueConsent), (.mergeQueuePaused, .mergeQueuePaused), (.mergeQueueReturned, .mergeQueueReturned),
    ])
    func aReportedOutcomeMapsWithItsSummaryAsTheBody(kind: NotificationKind, expected: SessionNotification.Kind) {
        let session = Self.session()
        let note = HostNotification(id: "n1", sessionID: session.id, kind: kind, body: "tests red")
        #expect(map(note, [session]) == SessionNotification(
            sessionID: session.id, kind: expected, sessionName: "main", projectName: "demo", detail: nil, body: "tests red"))
    }

    /// ADR 0056: among several agents the banner names the one it is about.
    @Test func amongSeveralAgentsTheNotificationNamesItsOwn() {
        var session = Self.session()
        let second = AgentID(host: Self.host, local: "b")
        session.agents.append(Agent(id: second, conversationID: nil, previousConversationIDs: [], title: "Review it"))
        let note = HostNotification(id: "n1", sessionID: session.id, kind: .finished, agentID: second)
        #expect(map(note, [session])?.agentName == "Review it")
        #expect(map(note, [Self.session()])?.agentName == nil)
    }

    /// ADR 0056: a question's wording and Reply are its own agent's, whatever the first agent waits on.
    @Test func aQuestionIsItsOwnAgents() {
        var session = Self.session(pending: PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion", detail: "First?"))
        let second = AgentID(host: Self.host, local: "b")
        var agent = Agent(id: second, conversationID: nil, previousConversationIDs: [])
        agent.pendingRequest = PendingRequestSummary(requestID: "q2", kind: .question, tool: "AskUserQuestion", detail: "Second?")
        session.agents.append(agent)
        let mapped = map(HostNotification(id: "n1", sessionID: session.id, kind: .waiting, agentID: second), [session])
        #expect(mapped?.question == ApprovalRef(agent: second, request: "q2"))
        #expect(mapped?.detail == "Second?" && mapped?.agentID == second)
    }

    @Test func aBrowserApprovalFromAnOlderDaemonMapsToNil() {
        let session = Self.session()
        let note = HostNotification(id: "n1", sessionID: session.id, kind: .browserApproval, title: "example.com")
        #expect(map(note, [session]) == nil)
    }

    @Test func anUnknownSessionMapsToNil() {
        #expect(map(Self.event(.finished, session: "gone"), [Self.session()]) == nil)
    }

    @Test func finishedNamesTheSessionAndProject() {
        let session = Self.session()
        #expect(map(Self.event(.finished), [session]) == SessionNotification(
            sessionID: session.id, kind: .finished, sessionName: "main", projectName: "demo", detail: nil))
    }

    /// #893: no session reads "Home"; a root session named after the project keeps its name.
    @Test func aRootSessionKeepsItsName() {
        var session = Self.session()
        session.name = Self.project.name
        #expect(map(Self.event(.finished), [session], projects: [Self.project])?.sessionName == Self.project.name)
    }

    @Test func aMissingProjectLeavesTheProjectNameEmpty() {
        #expect(map(Self.event(.finished), [Self.session()], projects: [])?.projectName == "")
    }

    @Test func stoppedCarriesTheExitMessage() {
        let exit = AgentExit(reason: .crashed, message: "Claude exited with status 2", at: Date(timeIntervalSince1970: 0))
        let result = map(Self.event(.stopped), [Self.session(exit: exit)])
        #expect(result?.kind == .stopped)
        #expect(result?.detail == "Claude exited with status 2")
    }

    @Test func waitingOnAnApprovalCarriesToolAndDetailFromTheMirror() {
        let pending = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "ls -la")
        let session = Self.session(pending: pending)
        let result = map(Self.event(.waiting, approval: HostNotificationApproval(agent: Self.agent, request: "r1")), [session])
        #expect(result == SessionNotification(
            sessionID: session.id, kind: .waiting, sessionName: "main", projectName: "demo", detail: "ls -la",
            approval: ApprovalRef(agent: Self.agent, request: "r1"), tool: "Bash"))
    }

    @Test func aMirrorLackingTheRequestKeepsTheApprovalWithoutToolOrDetail() {
        // The mirror still shows an older request (or none): the event's approval is the truth, the mirror only adds text.
        let older = PendingRequestSummary(requestID: "r0", kind: .approval, tool: "Edit", detail: "old")
        for session in [Self.session(), Self.session(pending: older)] {
            let result = map(Self.event(.waiting, approval: HostNotificationApproval(agent: Self.agent, request: "r1")), [session])
            #expect(result?.approval == ApprovalRef(agent: Self.agent, request: "r1"))
            #expect(result?.tool == nil)
            #expect(result?.detail == nil)
        }
    }

    /// #438: a question carries its own wording and the request a reply declines; never an approval.
    @Test func aQuestionCarriesItsWordingAndRequestButNoApproval() {
        let pending = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion", detail: "Which?")
        let result = map(Self.event(.waiting), [Self.session(pending: pending)])
        #expect(result?.kind == .waiting)
        #expect(result?.approval == nil)
        #expect(result?.tool == nil)
        #expect(result?.detail == "Which?")
        #expect(result?.question == ApprovalRef(agent: Self.agent, request: "q1"))
    }

    @Test func aWaitWithNothingPendingOrAnApprovalFirstHasNoQuestion() {
        #expect(map(Self.event(.waiting), [Self.session()])?.question == nil)
        let approval = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash")
        #expect(map(Self.event(.waiting), [Self.session(pending: approval)])?.question == nil)
        #expect(map(Self.event(.finished), [Self.session(pending: approval)])?.question == nil)
    }

    @Test func limitReachedCarriesKindAndReset() {
        let result = map(Self.event(.limitReached, limitKind: .weekly, resetsAt: Self.resets), [Self.session()])
        #expect(result?.kind == .limitReached)
        #expect(result?.limitKind == .weekly)
        #expect(result?.resetsAt == Self.resets)
    }

    @Test func limitResetCarriesTheClearedKind() {
        let result = map(Self.event(.limitReset, limitKind: .session), [Self.session()])
        #expect(result?.kind == .limitReset)
        #expect(result?.limitKind == .session)
        #expect(result?.resetsAt == nil)
    }

    @Test func terminalCarriesIdTitleAndBody() {
        let session = Self.session()
        let terminal = TerminalID(host: Self.host, local: "t1")
        let event = HostNotification(
            id: "n1", sessionID: session.id, kind: .terminal, terminalID: terminal, title: "Build", body: "done")
        let result = map(event, [session])
        #expect(result?.kind == .terminal)
        #expect(result?.terminalID == terminal)
        #expect(result?.title == "Build")
        #expect(result?.body == "done")
        #expect(result?.detail == nil)
        #expect(result?.sessionName == "main")
    }

    @Test func terminalWithoutTitleBodyOrTerminalStillMaps() {
        let result = map(Self.event(.terminal), [Self.session()])
        #expect(result?.kind == .terminal)
        #expect(result?.terminalID == nil)
        #expect(result?.title == nil)
        #expect(result?.body == nil)
    }

    @Test func terminalForAnUnknownSessionMapsToNil() {
        #expect(map(Self.event(.terminal, session: "gone"), [Self.session()]) == nil)
    }

    @Test func nonTerminalKindsCarryNoTerminalFields() {
        for kind in NotificationKind.allCases where kind != .terminal {
            let result = map(Self.event(kind), [Self.session()])
            #expect(result?.terminalID == nil)
            #expect(result?.title == nil)
            #expect(result?.body == nil)
        }
    }

    @Test func anOldShapeNotificationWithoutTheNewFieldsDecodesAndMaps() throws {
        let json = #"{"id":"n1","sessionID":"h:s","kind":"finished"}"#
        let event = try JSONDecoder().decode(HostNotification.self, from: Data(json.utf8))
        #expect(event.terminalID == nil && event.title == nil && event.body == nil)
        #expect(map(event, [Self.session()])?.kind == .finished)
    }
}
