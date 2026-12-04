import Foundation
import Testing
@testable import PercolatorProtocol

/// `LiveWork.count` (#1253): what a stop interrupts, the same as the daemon's drain waits for (background tasks too).
@Suite(.timeLimit(.minutes(1))) struct LiveWorkTests {
    private static let host = HostID(rawValue: "h")
    private static let epoch = Date(timeIntervalSince1970: 0)

    private static func terminal(_ local: String, _ state: TerminalState) -> TerminalInfo {
        TerminalInfo(id: TerminalID(host: host, local: local), name: "zsh", command: nil, cwd: "/", state: state, createdAt: epoch)
    }

    private static func agent(_ local: String, _ turn: AgentTurnState?, tasks: Int? = nil) -> Agent {
        Agent(id: AgentID(host: host, local: local), conversationID: nil, previousConversationIDs: [], turn: turn, runningTasks: tasks)
    }

    private static func session(_ local: String, status: SessionStatus = .idle, agents: [Agent] = [], terminals: [TerminalInfo] = []) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: "p"), name: local, workspace: .root,
            status: status, agents: agents, terminals: terminals, createdAt: epoch, lastActivityAt: epoch
        )
    }

    @Test func countsTerminalsTurnsAndBackgroundTasksOutsideArchivedSessions() {
        let active = Self.session(
            "s", status: .running,
            agents: [Self.agent("a1", .running, tasks: 2), Self.agent("a2", .waiting), Self.agent("a3", nil, tasks: 1), Self.agent("a4", nil, tasks: 0)],
            terminals: [Self.terminal("t1", .running), Self.terminal("t2", .exited)]
        )
        let archived = Self.session(
            "old", status: .archived, agents: [Self.agent("a5", .running, tasks: 4)], terminals: [Self.terminal("t3", .running)]
        )
        #expect(LiveWork.count(in: [active, archived]) == LiveWork(runningTerminals: 1, busyAgents: 2, backgroundTasks: 3))
        #expect(LiveWork.count(in: Snapshot(projects: [], sessions: [archived])).isIdle)
    }

    @Test func aBackgroundTaskAloneIsNotIdle() {
        let work = LiveWork.count(in: [Self.session("s", agents: [Self.agent("a", nil, tasks: 1)])])
        #expect(work == LiveWork(runningTerminals: 0, busyAgents: 0, backgroundTasks: 1))
        #expect(!work.isIdle)
    }

    @Test func idleOnlyWhenEveryCountIsZero() {
        #expect(LiveWork(runningTerminals: 0, busyAgents: 0).isIdle)
        #expect(!LiveWork(runningTerminals: 1, busyAgents: 0).isIdle)
        #expect(!LiveWork(runningTerminals: 0, busyAgents: 1).isIdle)
    }

    @Test func aNegativeTaskCountAddsNothing() {
        let work = LiveWork.count(in: [Self.session("s", agents: [Self.agent("a", nil, tasks: -2), Self.agent("b", nil, tasks: 1)])])
        #expect(work.backgroundTasks == 1)
    }
}
