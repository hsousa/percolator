import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

private let tail = "Archived history is deleted. The folder stays on disk."

@Suite(.timeLimit(.minutes(1))) @MainActor struct RemoveProjectConfirmationTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/r/demo", isGitRepository: true)

    static func session(
        _ n: String, project: ProjectID = project.id, status: SessionStatus = .idle, workspace: Workspace = .root,
        terminals: [TerminalState] = [], busyAgents: Int = 0
    ) -> Session {
        let agents = (0..<busyAgents).map {
            Agent(id: AgentID(host: host, local: "\(n)b\($0)"), conversationID: nil, previousConversationIDs: [], turn: .running)
        }
        let infos = terminals.enumerated().map {
            TerminalInfo(
                id: TerminalID(host: host, local: "\(n)t\($0.offset)"), name: "sh", command: nil, cwd: "/", state: $0.element,
                createdAt: Date(timeIntervalSince1970: 0)
            )
        }
        return Session(
            id: SessionID(host: host, local: n), projectID: project, name: n, workspace: workspace, status: status, agents: agents,
            terminals: infos, createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func confirmation(_ sessions: [Session]) -> RemoveProjectConfirmation {
        RemoveProjectConfirmation(project: Self.project, sessions: sessions)
    }

    @Test func theTitleNamesTheProject() {
        #expect(confirmation([]).title == "Remove “demo” from Percolator?")
    }

    @Test func noWorkSaysOnlyWhatGoesAndDoesNotForce() {
        let c = confirmation([Self.session("a", terminals: [.exited])])
        #expect(c.message == tail)
        #expect(c.force == false)
        #expect(c.liveWork == LiveWork(runningTerminals: 0, busyAgents: 0))
    }

    @Test func aProjectWithNoSessionsAtAllDoesNotForce() {
        let c = confirmation([])
        #expect(c.message == tail)
        #expect(c.force == false)
        #expect(c.hasOwnedWorktrees == false)
    }

    @Test(arguments: [
        ([TerminalState.running], 0, "1 terminal is running and will stop. " + tail),
        ([.running, .running], 0, "2 terminals are running and will stop. " + tail),
        ([], 1, "1 agent is running and will stop. " + tail),
        ([], 3, "3 agents are running and will stop. " + tail),
        ([.running, .running], 1, "2 terminals and 1 agent are running and will stop. " + tail),
    ])
    func runningWorkIsNamedAndForced(terminals: [TerminalState], agents: Int, expected: String) {
        let c = confirmation([Self.session("a", terminals: terminals, busyAgents: agents)])
        #expect(c.message == expected)
        #expect(c.force)
    }

    /// #1253: the daemon refuses an unforced removal while a background task runs, so the dialog names it and forces.
    @Test func aBackgroundTaskAloneIsNamedAndForced() {
        let task = Agent(id: AgentID(host: Self.host, local: "t"), conversationID: nil, previousConversationIDs: [], runningTasks: 2)
        var session = Self.session("a")
        session.agents = [task]
        let c = confirmation([session])
        #expect(c.liveWork == LiveWork(runningTerminals: 0, busyAgents: 0, backgroundTasks: 2))
        #expect(c.message == "2 background tasks are running and will stop. " + tail)
        #expect(c.force)
        session.agents[0].turn = .running
        session.agents[0].runningTasks = 1
        #expect(confirmation([session]).message == "1 agent and 1 background task are running and will stop. " + tail)
    }

    @Test func askedAgainAfterBusyWithAnIdleMirrorSaysWorkStartedAndForces() {
        let c = RemoveProjectConfirmation(project: Self.project, sessions: [Self.session("a")], afterBusy: true)
        #expect(c.message == "Work started in this project and will stop. " + tail)
        #expect(c.force)
        #expect(c.liveWork == LiveWork(runningTerminals: 0, busyAgents: 0))
    }

    @Test func askedAgainAfterBusyWithCountsNamesThemAndForces() {
        let c = RemoveProjectConfirmation(project: Self.project, sessions: [Self.session("a", busyAgents: 1)], afterBusy: true)
        #expect(c.message == "1 agent is running and will stop. " + tail)
        #expect(c.force)
    }

    /// #1592: the daemon refuses an unforced removal while work is queued, so the dialog names it and forces.
    @Test func queuedWorkIsNamedAndForced() {
        func queue(_ count: Int) -> ProjectMergeQueue {
            ProjectMergeQueue(projectID: Self.project.id, entries: (0..<count).map { MergeQueueFixtures.entry("\($0)") })
        }
        let one = RemoveProjectConfirmation(project: Self.project, sessions: [], queue: queue(1))
        #expect(one.message == "1 submission is in the merge queue and won't land. " + tail && one.force)
        let both = RemoveProjectConfirmation(project: Self.project, sessions: [Self.session("a", busyAgents: 1)], queue: queue(2), afterBusy: true)
        #expect(both.message == "1 agent is running and will stop. 2 submissions are in the merge queue and won't land. " + tail)
        #expect(!RemoveProjectConfirmation(project: Self.project, sessions: [], queue: queue(0)).force)
    }

    @Test func theFirstPromptIsNotAfterBusy() {
        #expect(confirmation([Self.session("a")]).afterBusy == false)
        #expect(confirmation([Self.session("a", busyAgents: 1)]).message == "1 agent is running and will stop. " + tail)
    }

    @Test func archivedSessionsAndOtherProjectsDoNotCount() {
        let c = confirmation([
            Self.session("old", status: .archived, terminals: [.running], busyAgents: 2),
            Self.session("elsewhere", project: ProjectID(host: Self.host, local: "q"), terminals: [.running], busyAgents: 1),
        ])
        #expect(c.message == tail)
        #expect(c.force == false)
    }

    @Test func ownedWorktreesOnRecordOfferDeletion() {
        let owned = Workspace.worktree(path: "/w/a", branch: "a", baseRef: "main", owned: true)
        let adopted = Workspace.worktree(path: "/w/b", branch: "b", baseRef: nil, owned: false)
        #expect(confirmation([Self.session("a", workspace: owned)]).hasOwnedWorktrees)
        #expect(confirmation([Self.session("a", status: .archived, workspace: owned)]).hasOwnedWorktrees)
        #expect(confirmation([Self.session("b", workspace: adopted)]).hasOwnedWorktrees == false)
        #expect(confirmation([Self.session("r")]).hasOwnedWorktrees == false)
        #expect(
            confirmation([Self.session("x", project: ProjectID(host: Self.host, local: "q"), workspace: owned)]).hasOwnedWorktrees
                == false
        )
    }

    @Test func theKeptAlertCountsAndListsTheWorktrees() {
        let one = RemoveProjectKept(projectName: "demo", worktrees: [KeptWorktree(path: "/w/a", reason: .dirty)])
        #expect(one.title == "Kept 1 worktree with changes")
        #expect(one.message == "/w/a (uncommitted changes)")
        let unmerged = RemoveProjectKept(projectName: "demo", worktrees: [KeptWorktree(path: "/w/b", reason: .unmerged)])
        #expect(unmerged.message == "/w/b (unmerged commits)")
        let two = RemoveProjectKept(projectName: "demo", worktrees: [
            KeptWorktree(path: "/w/a", reason: .dirty), KeptWorktree(path: "/w/b", reason: .unmerged),
        ])
        #expect(two.title == "Kept 2 worktrees with changes")
        #expect(two.message == "/w/a (uncommitted changes)\n/w/b (unmerged commits)")
    }
}
