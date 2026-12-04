import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

private let restartStops =
    " Restarting the daemon stops them: terminals restart with a new shell and running agent turns are continued once it is back."
    + " Restart When Idle waits for running turns and background tasks to finish; prompts sent meanwhile are sent after the restart."
private let quitStops =
    " Quitting the daemon stops them: terminals restart with a new shell when it starts again and running agent turns are continued then."
    + " Quit When Idle waits for running turns and background tasks to finish."

@Suite(.timeLimit(.minutes(1))) @MainActor struct DaemonActionPromptTests {
    static let host = HostID(rawValue: "h")

    static func session(
        _ n: String, status: SessionStatus = .idle, terminals: [TerminalState] = [], busyAgents: Int = 0, idleAgents: Int = 0,
        backgroundTasks: Int = 0
    ) -> Session {
        let agents = (0..<busyAgents).map { Agent(id: AgentID(host: host, local: "\(n)b\($0)"), conversationID: nil, previousConversationIDs: [], turn: .running) }
            + (0..<idleAgents).map { Agent(id: AgentID(host: host, local: "\(n)i\($0)"), conversationID: nil, previousConversationIDs: []) }
            + (backgroundTasks > 0 ? [Agent(id: AgentID(host: host, local: "\(n)task"), conversationID: nil, previousConversationIDs: [], runningTasks: backgroundTasks)] : [])
        let infos = terminals.enumerated().map {
            TerminalInfo(id: TerminalID(host: host, local: "\(n)t\($0.offset)"), name: "sh", command: nil, cwd: "/", state: $0.element, createdAt: Date(timeIntervalSince1970: 0))
        }
        return Session(
            id: SessionID(host: host, local: n), projectID: ProjectID(host: host, local: "p"), name: n, workspace: .root,
            status: status, agents: agents, terminals: infos,
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    private static let busy = [
        session("a", terminals: [.running, .exited], busyAgents: 1, idleAgents: 2),
        session("b", terminals: [.running], busyAgents: 1),
        session("gone", status: .archived, terminals: [.running], busyAgents: 3)
    ]
    private static let connected = DaemonStore.Connection.connected(daemonVersion: "1")

    @Test func connectedCountsRunningTerminalsAndBusyAgentsOfLiveSessionsOnly() {
        let prompt = DaemonActionPrompt(action: .restart, sessions: Self.busy, connection: Self.connected, mismatch: nil)
        #expect(prompt.work == LiveWork(runningTerminals: 2, busyAgents: 2))
    }

    @Test func connectedWithNothingRunningConfirmsWithAShortMessage() {
        let prompt = DaemonActionPrompt(action: .restart, sessions: [], connection: Self.connected, mismatch: nil)
        #expect(prompt.title == "Restart the daemon?")
        #expect(prompt.confirmTitle == "Restart")
        #expect(prompt.nowTitle == nil)
        #expect(prompt.cancelTitle == "Cancel")
        #expect(prompt.message == "Nothing is running in the daemon. Percolator reconnects once it is back.")
    }

    @Test func returnCancelsWhileTerminalsMayRun() {
        #expect(DaemonActionPrompt(action: .quit, work: LiveWork(runningTerminals: 1, busyAgents: 0)).returnCancels)
        #expect(DaemonActionPrompt(action: .restart, work: nil).returnCancels)
        #expect(!DaemonActionPrompt(action: .restart, work: LiveWork(runningTerminals: 0, busyAgents: 2)).returnCancels)
        #expect(!DaemonActionPrompt(action: .quit, work: LiveWork(runningTerminals: 0, busyAgents: 0)).returnCancels)
        #expect(!DaemonActionPrompt(action: .quit, work: LiveWork(runningTerminals: 0, busyAgents: 0, backgroundTasks: 1)).returnCancels)
    }

    @Test(arguments: [
        Optional(LiveWork(runningTerminals: 0, busyAgents: 1)), Optional(LiveWork(runningTerminals: 1, busyAgents: 0)),
        Optional(LiveWork(runningTerminals: 0, busyAgents: 0, backgroundTasks: 1)), nil,
    ])
    func workThatMayRunOffersWhenIdleFirstAndNowBeside(work: LiveWork?) {
        let restart = DaemonActionPrompt(action: .restart, work: work)
        #expect(restart.confirmTitle == "Restart When Idle")
        #expect(restart.nowTitle == "Restart Now")
        #expect(restart.nowIdentifier == "restart-daemon-confirm-now")
        let quit = DaemonActionPrompt(action: .quit, work: work)
        #expect(quit.confirmTitle == "Quit When Idle")
        #expect(quit.nowTitle == "Quit Now")
        #expect(quit.nowIdentifier == "quit-daemon-confirm-now")
    }

    @Test(arguments: [
        DaemonStore.Connection.connecting, .reconnecting(attempt: 2), .blocked(reason: "key"), .stopped
    ])
    func staleSessionsAreNeverUsedWhenNotConnected(connection: DaemonStore.Connection) {
        let prompt = DaemonActionPrompt(action: .restart, sessions: Self.busy, connection: connection, mismatch: nil)
        #expect(prompt.work == nil)
        #expect(prompt.message.hasPrefix("This daemon can't report what's running."))
        #expect(!prompt.message.contains("Nothing is running"))
    }

    @Test func aMismatchUsesTheDaemonsOwnCounts() {
        let details = VersionMismatch(daemonVersion: "1", protocolVersion: 25, runningTerminals: 3, busyAgents: 1)
        let prompt = DaemonActionPrompt(
            action: .restart, sessions: Self.busy, connection: .versionMismatch, mismatch: MismatchInfo(message: "m", details: details)
        )
        #expect(prompt.work == LiveWork(runningTerminals: 3, busyAgents: 1))
        #expect(prompt.message.hasPrefix("3 terminals and 1 agent are running."))
    }

    /// #1253: a daemon reporting only a background task is not idle; one predating the count reports none.
    @Test func aMismatchCountsTheDaemonsBackgroundTasks() {
        let details = VersionMismatch(daemonVersion: "1", protocolVersion: 173, runningTerminals: 0, busyAgents: 0, backgroundTasks: 1)
        let prompt = DaemonActionPrompt(
            action: .quit, sessions: [], connection: .versionMismatch, mismatch: MismatchInfo(message: "m", details: details)
        )
        #expect(prompt.work == LiveWork(runningTerminals: 0, busyAgents: 0, backgroundTasks: 1))
        #expect(prompt.confirmTitle == "Quit When Idle")
        #expect(prompt.message == "1 background task is running." + quitStops)
        let older = VersionMismatch(daemonVersion: "1", protocolVersion: 172, runningTerminals: 0, busyAgents: 0)
        #expect(RunningWorkMessage.work(older) == LiveWork(runningTerminals: 0, busyAgents: 0))
    }

    /// #1253: an agent whose only work is a background task (no turn) still makes Quit ask When Idle or Now.
    @Test func aConnectedBackgroundTaskAloneOffersWhenIdleAndNow() {
        let sessions = [Self.session("a", idleAgents: 1, backgroundTasks: 1)]
        let prompt = DaemonActionPrompt(action: .quit, sessions: sessions, connection: Self.connected, mismatch: nil)
        #expect(prompt.work == LiveWork(runningTerminals: 0, busyAgents: 0, backgroundTasks: 1))
        #expect(prompt.confirmTitle == "Quit When Idle")
        #expect(prompt.nowTitle == "Quit Now")
        #expect(!prompt.returnCancels)
        #expect(prompt.message == "1 background task is running." + quitStops)
    }

    @Test(arguments: [
        (0, 0, 2, "2 background tasks are running." + restartStops),
        (0, 1, 1, "1 agent and 1 background task are running." + restartStops),
        (1, 2, 3, "1 terminal, 2 agents and 3 background tasks are running." + restartStops),
    ] as [(Int, Int, Int, String)])
    func theMessageNamesBackgroundTasks(terminals: Int, agents: Int, tasks: Int, expected: String) {
        let work = LiveWork(runningTerminals: terminals, busyAgents: agents, backgroundTasks: tasks)
        #expect(DaemonActionPrompt(action: .restart, work: work).message == expected)
    }

    @Test func aMismatchWithoutCountsIsUnknownNotZero() {
        let bare = VersionMismatch(daemonVersion: "1", protocolVersion: 25)
        for info in [nil, MismatchInfo(message: "m", details: nil), MismatchInfo(message: "m", details: bare)] {
            let prompt = DaemonActionPrompt(action: .restart, sessions: Self.busy, connection: .versionMismatch, mismatch: info)
            #expect(prompt.work == nil)
            #expect(prompt.message.hasPrefix("This daemon can't report what's running."))
        }
    }

    @Test(arguments: [
        (1, 0, "1 terminal is running." + restartStops),
        (2, 0, "2 terminals are running." + restartStops),
        (0, 1, "1 agent is running." + restartStops),
        (0, 2, "2 agents are running." + restartStops),
        (1, 1, "1 terminal and 1 agent are running." + restartStops),
        (2, 3, "2 terminals and 3 agents are running." + restartStops)
    ] as [(Int, Int, String)])
    func theMessageNamesWhatStops(terminals: Int, agents: Int, expected: String) {
        #expect(DaemonActionPrompt(action: .restart, work: LiveWork(runningTerminals: terminals, busyAgents: agents)).message == expected)
    }

    @Test func aQuitPromptHasItsOwnWordsAndIdentifiers() {
        let prompt = DaemonActionPrompt(action: .quit, work: LiveWork(runningTerminals: 0, busyAgents: 0))
        #expect(prompt.title == "Quit the daemon?")
        #expect(prompt.confirmTitle == "Quit")
        #expect(prompt.cancelTitle == "Cancel")
        #expect(prompt.message == "Nothing is running in the daemon. Open Percolator to start it again.")
        #expect(prompt.confirmIdentifier == "quit-daemon-confirm-quit")
        #expect(prompt.cancelIdentifier == "quit-daemon-confirm-cancel")
        let restart = DaemonActionPrompt(action: .restart, work: nil)
        #expect(restart.confirmIdentifier == "restart-daemon-confirm-restart")
        #expect(restart.cancelIdentifier == "restart-daemon-confirm-cancel")
    }

    @Test(arguments: [
        (1, 0, "1 terminal is running." + quitStops),
        (2, 3, "2 terminals and 3 agents are running." + quitStops),
    ] as [(Int, Int, String)])
    func theQuitMessageNamesWhatStops(terminals: Int, agents: Int, expected: String) {
        #expect(DaemonActionPrompt(action: .quit, work: LiveWork(runningTerminals: terminals, busyAgents: agents)).message == expected)
    }

    @Test func anUnknownQuitIsNotZero() {
        #expect(DaemonActionPrompt(action: .quit, work: nil).message.hasPrefix("This daemon can't report what's running."))
    }

    @Test func aQuitPromptCountsTheConnectedDaemonsWork() {
        let prompt = DaemonActionPrompt(action: .quit, sessions: Self.busy, connection: Self.connected, mismatch: nil)
        #expect(prompt.work == LiveWork(runningTerminals: 2, busyAgents: 2))
        #expect(prompt.message == "2 terminals and 2 agents are running." + quitStops)
        let stopped = DaemonActionPrompt(action: .quit, sessions: Self.busy, connection: .stopped, mismatch: nil)
        #expect(stopped.work == nil)
    }
}
