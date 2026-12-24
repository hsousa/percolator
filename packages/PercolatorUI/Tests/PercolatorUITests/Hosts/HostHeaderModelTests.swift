import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The iOS sessions list's host header (#434): name large, status line under it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostHeaderModelTests {
    typealias F = HostFixtures

    @Test func aConnectedHostCountsItsSessions() {
        #expect(HostHeaderModel.status(dot: .connected, sessions: 0) == "Connected · No sessions")
        #expect(HostHeaderModel.status(dot: .connected, sessions: 1) == "Connected · 1 session")
        #expect(HostHeaderModel.status(dot: .connected, sessions: 7) == "Connected · 7 sessions")
    }

    @Test func aHostThatIsNotConnectedSaysOnlyItsState() {
        #expect(HostHeaderModel.status(dot: .connecting, sessions: 3) == "Connecting")
        #expect(HostHeaderModel.status(dot: .offline, sessions: 3) == "Offline")
        #expect(HostHeaderModel.status(dot: .attention, sessions: 3) == "Needs attention")
    }

    @Test func aRemoteThatHasNotConnectedReadsConnecting() throws {
        let hosts = F.remoteOnlyHosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let header = HostHeaderModel(studio)
        #expect(header.name == "Studio")
        #expect(header.dot == .connecting)
        #expect(header.status == "Connecting")
        #expect(header.state == .offline(attempt: 0, name: "Studio"))
    }

    @Test func aConnectedHostCountsOnlyLiveSessions() async throws {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(local: nil, registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))) { _, _ in
            F.SessionsConnector(host: "studio", sessions: [(.idle, false), (.running, false), (.archived, false)])
        }
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        hosts.startAll()
        defer { Task { await hosts.stopAll() } }
        #expect(await F.eventually { studio.status == .connected })
        let header = HostHeaderModel(studio)
        #expect(header.dot == .connected)
        #expect(header.status == "Connected · 2 sessions")
        #expect(header.state == HostStateModel.none)
    }

    /// ADR 0056: showing an agent's tab reads that agent, while the app is in front; one behind another tab stays unread.
    @Test func onlyTheUnreadAgentsOnScreenAreReadWhileActive() {
        let host = HostID(rawValue: "h")
        let ids = ["a", "b", "c"].map { AgentID(host: host, local: $0) }
        let agents = zip(ids, [true, true, false]).map { Agent(id: $0, conversationID: nil, previousConversationIDs: [], unread: $1) }
        let session = Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "s", workspace: .root,
            status: .idle, agents: agents, createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
        #expect(SessionsListRules.agentsRead(in: session, shown: [ids[1], ids[2]], isActive: true) == [ids[1]])
        #expect(SessionsListRules.agentsRead(in: session, shown: Set(ids), isActive: true) == [ids[0], ids[1]])
        #expect(SessionsListRules.agentsRead(in: session, shown: Set(ids), isActive: false).isEmpty)
        #expect(SessionsListRules.agentsRead(in: session, shown: [], isActive: true).isEmpty)
    }
}
