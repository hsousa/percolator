import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

private let restartStops =
    " Restarting the daemon stops them: terminals restart with a new shell and agents lose the turn in progress."

@Suite @MainActor struct RestartDaemonPromptTests {
    static let host = HostID(rawValue: "h")

    static func session(
        _ n: String, status: SessionStatus = .idle, terminals: [TerminalState] = [], busyAgents: Int = 0, idleAgents: Int = 0
    ) -> Session {
        let agents = (0..<busyAgents).map { Agent(id: AgentID(host: host, local: "\(n)b\($0)"), claudeSessionID: nil, previousClaudeSessionIDs: [], turn: .running) }
            + (0..<idleAgents).map { Agent(id: AgentID(host: host, local: "\(n)i\($0)"), claudeSessionID: nil, previousClaudeSessionIDs: []) }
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
        let prompt = RestartDaemonPrompt(sessions: Self.busy, connection: Self.connected, mismatch: nil)
        #expect(prompt.work == LiveWork(runningTerminals: 2, busyAgents: 2))
    }

    @Test func connectedWithNothingRunningConfirmsWithAShortMessage() {
        let prompt = RestartDaemonPrompt(sessions: [], connection: Self.connected, mismatch: nil)
        #expect(prompt.title == "Restart the daemon?")
        #expect(prompt.confirmTitle == "Restart")
        #expect(prompt.cancelTitle == "Cancel")
        #expect(prompt.message == "Nothing is running in the daemon. Percolator reconnects once it is back.")
    }

    @Test(arguments: [
        DaemonStore.Connection.connecting, .reconnecting(attempt: 2), .blocked(reason: "key")
    ])
    func staleSessionsAreNeverUsedWhenNotConnected(connection: DaemonStore.Connection) {
        let prompt = RestartDaemonPrompt(sessions: Self.busy, connection: connection, mismatch: nil)
        #expect(prompt.work == nil)
        #expect(prompt.message.hasPrefix("This daemon can't report what's running."))
        #expect(!prompt.message.contains("Nothing is running"))
    }

    @Test func aMismatchUsesTheDaemonsOwnCounts() {
        let details = VersionMismatch(daemonVersion: "1", protocolVersion: 25, runningTerminals: 3, busyAgents: 1)
        let prompt = RestartDaemonPrompt(
            sessions: Self.busy, connection: .versionMismatch, mismatch: MismatchInfo(message: "m", details: details)
        )
        #expect(prompt.work == LiveWork(runningTerminals: 3, busyAgents: 1))
        #expect(prompt.message.hasPrefix("3 terminals and 1 agent are running."))
    }

    @Test func aMismatchWithoutCountsIsUnknownNotZero() {
        let bare = VersionMismatch(daemonVersion: "1", protocolVersion: 25)
        for info in [nil, MismatchInfo(message: "m", details: nil), MismatchInfo(message: "m", details: bare)] {
            let prompt = RestartDaemonPrompt(sessions: Self.busy, connection: .versionMismatch, mismatch: info)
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
        #expect(RestartDaemonPrompt(work: LiveWork(runningTerminals: terminals, busyAgents: agents)).message == expected)
    }

    // MARK: AppModel

    actor Kicks {
        private(set) var count = 0
        func record() { count += 1 }
    }

    private func model(
        kicks: Kicks, answer: Bool, arguments: [String] = ["Percolator"],
        asked: @escaping @MainActor (RestartDaemonPrompt) -> Void = { _ in }
    ) -> AppModel {
        let service = DaemonLauncherTests.FakeService(.enabled)
        let model = AppModel(
            options: LaunchOptions(arguments: arguments, environment: [:]), service: service,
            connector: AppModelTests.NeverConnects(), kickstarter: { _ in await kicks.record(); return 0 }
        )
        model.confirmRestart = { prompt in asked(prompt); return answer }
        return model
    }

    @Test func restartingKickstartsOnlyAfterConfirmation() async {
        let kicks = Kicks()
        var prompts: [RestartDaemonPrompt] = []
        let model = model(kicks: kicks, answer: true) { prompts.append($0) }
        #expect(await kicks.count == 0)
        await model.restartDaemon()
        // Never connected: the work is unknown, not "nothing is running".
        #expect(prompts == [RestartDaemonPrompt(work: nil)])
        #expect(await kicks.count == 1)
    }

    @Test func cancellingNeverKickstarts() async {
        let kicks = Kicks()
        let model = model(kicks: kicks, answer: false)
        await model.restartDaemon()
        #expect(await kicks.count == 0)
    }

    @Test func aRunningReplaceMeansNoPromptAndNoRestart() async {
        let kicks = Kicks()
        var prompts = 0
        let model = model(kicks: kicks, answer: true) { _ in prompts += 1 }
        model.isReplacing = true
        await model.restartDaemon()
        #expect(prompts == 0)
        #expect(await kicks.count == 0)
    }

    @Test func aReplaceThatStartedWhileTheAlertWasUpCancelsTheRestart() async {
        let kicks = Kicks()
        let model = model(kicks: kicks, answer: true)
        model.confirmRestart = { [unowned model] _ in model.isReplacing = true; return true }
        await model.restartDaemon()
        #expect(await kicks.count == 0)
    }

    @Test func withoutALauncherThereIsNoPromptAndNoRestart() async {
        let kicks = Kicks()
        var prompts = 0
        let model = model(kicks: kicks, answer: true, arguments: ["Percolator", "-UITesting", "-SkipDaemonRegistration"]) { _ in prompts += 1 }
        #expect(model.launcher == nil)
        await model.restartDaemon()
        #expect(prompts == 0)
        #expect(await kicks.count == 0)
    }
}
