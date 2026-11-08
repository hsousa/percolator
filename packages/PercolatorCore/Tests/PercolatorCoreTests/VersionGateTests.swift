import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

extension VersionGate {
    /// The gate test handlers use: daemon version "test", the current protocol.
    static let test = VersionGate(daemonVersion: "test", protocolVersion: ProtocolVersion.current)
}

@Suite(.timeLimit(.minutes(1))) struct VersionGateTests {
    static let host = HostID(rawValue: "h")
    static let epoch = Date(timeIntervalSince1970: 0)
    let gate = VersionGate(daemonVersion: "1.2.3", protocolVersion: 26)

    private static func terminal(_ local: String, _ state: TerminalState) -> TerminalInfo {
        TerminalInfo(id: TerminalID(host: host, local: local), name: "zsh", command: nil, cwd: "/", state: state, createdAt: epoch)
    }

    private static func agent(_ local: String, _ turn: AgentTurnState?) -> Agent {
        Agent(id: AgentID(host: host, local: local), conversationID: nil, previousConversationIDs: [], turn: turn)
    }

    private static func session(_ local: String, status: SessionStatus, agents: [Agent], terminals: [TerminalInfo]) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: "p"), name: local, workspace: .root,
            status: status, agents: agents, terminals: terminals, createdAt: epoch, lastActivityAt: epoch
        )
    }

    @Test func aHelloAtTheDaemonsVersionPasses() {
        #expect(gate.refusal(for: Hello(protocolVersion: 26, clientKind: .test), live: LiveWork(runningTerminals: 3, busyAgents: 1)) == nil)
        #expect(gate.refusal(for: Hello(protocolVersion: 26, clientKind: .test), live: nil) == nil)
    }

    @Test func aMismatchOnTheLocalSocketCarriesVersionsAndCounts() throws {
        let error = try #require(gate.refusal(for: Hello(protocolVersion: 25, clientKind: .test), live: LiveWork(runningTerminals: 2, busyAgents: 1)))
        #expect(error.code == .versionMismatch)
        #expect(error.message == "Daemon speaks protocol 26, client sent 25")
        #expect(error.mismatch == VersionMismatch(daemonVersion: "1.2.3", protocolVersion: 26, runningTerminals: 2, busyAgents: 1))
    }

    @Test func aMismatchWithoutLiveWorkCarriesVersionsOnly() throws {
        let error = try #require(gate.refusal(for: Hello(protocolVersion: 27, clientKind: .ios), live: nil))
        #expect(error.code == .versionMismatch)
        #expect(error.message == "Daemon speaks protocol 26, client sent 27")
        let mismatch = try #require(error.mismatch)
        #expect(mismatch.daemonVersion == "1.2.3")
        #expect(mismatch.protocolVersion == 26)
        #expect(mismatch.runningTerminals == nil)
        #expect(mismatch.busyAgents == nil)
    }

    @Test func liveWorkCountsRunningTerminalsAndBusyAgentsOutsideArchivedSessions() {
        let active = Self.session(
            "s", status: .running,
            agents: [Self.agent("a1", .running), Self.agent("a2", .waiting), Self.agent("a3", nil)],
            terminals: [Self.terminal("t1", .running), Self.terminal("t2", .exited)]
        )
        let archived = Self.session(
            "old", status: .archived, agents: [Self.agent("a4", .running)], terminals: [Self.terminal("t3", .running)]
        )
        let snapshot = Snapshot(projects: [], sessions: [active, archived])
        #expect(LiveWork.count(in: snapshot) == LiveWork(runningTerminals: 1, busyAgents: 2))
        #expect(LiveWork.count(in: Snapshot(projects: [], sessions: [])) == LiveWork(runningTerminals: 0, busyAgents: 0))
    }

    @Test func theProtocolOverrideIsDebugOnly() {
        let set = ["PERCOLATOR_PROTOCOL_VERSION_OVERRIDE": "27"]
        #expect(ProtocolVersionOverride.value(environment: set, debug: false) == nil)
        #expect(ProtocolVersionOverride.value(environment: set, debug: true) == 27)
        #expect(ProtocolVersionOverride.value(environment: [:], debug: true) == nil)
        #expect(ProtocolVersionOverride.protocolVersion(environment: set, debug: true) == 27)
        #expect(ProtocolVersionOverride.protocolVersion(environment: set, debug: false) == ProtocolVersion.current)
        #expect(ProtocolVersionOverride.protocolVersion(environment: ["PERCOLATOR_PROTOCOL_VERSION_OVERRIDE": "x"], debug: true) == ProtocolVersion.current)
    }

    @Test(arguments: ["", "x", "0", "-1", "27.5", " 27"])
    func anOverrideThatIsNotAPositiveIntegerIsIgnored(_ raw: String) {
        #expect(ProtocolVersionOverride.value(environment: ["PERCOLATOR_PROTOCOL_VERSION_OVERRIDE": raw], debug: true) == nil)
    }
}
