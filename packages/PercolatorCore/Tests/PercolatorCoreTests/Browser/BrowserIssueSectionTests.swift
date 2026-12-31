import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// What Percolator's section says on an issue's page (#1707).
@Suite(.timeLimit(.minutes(1))) struct BrowserIssueSectionTests {
    static let host = HostID(rawValue: "t")
    static let issue = WorkItemRecognizer.item(for: "https://github.com/Acme/Widgets/issues/42")!

    static func session(
        _ id: String, on item: WorkItem? = issue, name: String? = nil, status: SessionStatus = .idle, at time: TimeInterval = 1,
        workspace: Workspace = .root, outcome: SessionOutcome? = nil, pending: PendingRequestSummary.Kind? = nil
    ) -> Session {
        var agent = Agent(id: AgentID(host: host, local: "a-\(id)"), conversationID: nil, previousConversationIDs: [], outcome: outcome)
        agent.pendingRequest = pending.map { PendingRequestSummary(requestID: "r", kind: $0, tool: "Bash") }
        var session = Session(
            id: SessionID(host: host, local: id), projectID: ProjectID(host: host, local: "p"), name: name ?? id, workspace: workspace,
            status: status, agents: [agent], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: time))
        session.workItem = item
        return session
    }

    static let elsewhere = session("tab", on: nil)

    private func section(_ sessions: [Session], in tab: Session = elsewhere) -> BrowserIssueSection {
        BrowserIssueSection(Self.issue, in: tab, among: sessions + [tab])
    }

    @Test func anIssueWithoutASessionOffersOne() {
        #expect(section([]).json == #"{"issue":"acme/widgets#42"}"#)
        #expect(section([Self.session("old", status: .archived)]).session == nil, "archived sessions don't count")
    }

    @Test func theMostRecentlyActiveOneIsShownWithACount() {
        let sessions = [Self.session("a", at: 1), Self.session("b", at: 9), Self.session("c", at: 5)]
        #expect(section(sessions).session == .init(name: "b", status: "Idle", more: "2 more sessions"))
        #expect(section(Array(sessions.prefix(2))).session?.more == "1 more session")
        let other = WorkItemRecognizer.item(for: "https://github.com/acme/widgets/issues/43")
        #expect(section([Self.session("d", on: other)]).session == nil, "another issue's")
    }

    /// As the button beside the address, which is not there in the issue's own session.
    @Test func aTabOfTheIssuesSessionShowsThatOneWithoutAButton() {
        let own = Self.session("own", at: 1)
        #expect(section([Self.session("newer", at: 9)], in: own).session == .init(name: "own", status: "Idle", more: "1 more session", own: true))
    }

    @Test func branchAndOutcomeInWords() {
        let workspace = Workspace.worktree(path: "/w", branch: "42-rows", baseRef: nil, owned: true)
        let done = SessionOutcome(state: .done, summary: "Rows move", at: Date(timeIntervalSince1970: 1))
        var session = Self.session("a", workspace: workspace, outcome: done)
        #expect(section([session]).session == .init(name: "a", status: "Idle", detail: "42-rows", outcome: "Done: Rows move"))
        session.git = GitSummary(branch: "renamed")
        #expect(section([session]).session?.detail == "renamed", "the branch checked out now")
        for (state, words) in [(SessionOutcomeState.blocked, "Blocked: x"), (.failed, "Failed: x"), (.handoff, "Your turn: x")] {
            let outcome = SessionOutcome(state: state, summary: "x", at: Date(timeIntervalSince1970: 1))
            #expect(section([Self.session("a", outcome: outcome)]).session?.outcome == words)
        }
        let inferred = SessionOutcome(state: .done, summary: "Landed", at: Date(timeIntervalSince1970: 1), inferred: true)
        #expect(section([Self.session("a", outcome: inferred)]).session?.outcome == "Landed (inferred: the agent didn't report)")
    }

    @Test(arguments: [
        (SessionStatus.creating, "Creating"), (.idle, "Idle"), (.running, "Working"), (.waiting, "Waiting for you"),
        (.stopped, "Stopped"), (.missing, "Workspace missing"),
    ])
    func statusInWords(_ status: SessionStatus, words: String) {
        #expect(section([Self.session("a", status: status)]).session?.status == words)
    }

    @Test func whatItWaitsForComesFirst() {
        #expect(section([Self.session("a", status: .waiting, pending: .question)]).session?.status == "Waiting for an answer")
        #expect(section([Self.session("a", status: .waiting, pending: .approval)]).session?.status == "Waiting for approval")
    }

    /// The host refuses a state over 4096 bytes.
    @Test(arguments: ["é", "\"", "\\", "\u{1}", "👨‍👩‍👧‍👦", "a\n"])
    func longTextIsCut(_ piece: String) throws {
        let long = String(repeating: piece, count: 5000)
        let outcome = SessionOutcome(state: .handoff, summary: long, at: Date(timeIntervalSince1970: 1))
        let session = Self.session("a", name: long, workspace: .worktree(path: "/w", branch: long, baseRef: nil, owned: true), outcome: outcome)
        let made = section([session])
        #expect(made.json.utf8.count <= 4096)
        let name = try #require(made.session?.name)
        #expect(name.hasSuffix("…") && name.utf8.count <= BrowserIssueSection.maxText + 3 && !name.contains("\n"))
    }
}
