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

    /// Selecting a session marks it seen only while it is unread and the app is in front.
    @Test func selectingMarksSeenOnlyAnUnreadSessionWhileActive() {
        let host = HostID(rawValue: "h")
        func session(unread: Bool, status: SessionStatus = .idle) -> Session {
            Session(
                id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "s", workspace: .root,
                status: status, agents: [Agent(id: AgentID(host: host, local: "a"), conversationID: nil, previousConversationIDs: [], unread: unread)],
                createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
            )
        }
        #expect(SessionsListRules.marksSeen(session(unread: true), isActive: true))
        #expect(!SessionsListRules.marksSeen(session(unread: true), isActive: false))
        #expect(!SessionsListRules.marksSeen(session(unread: false), isActive: true))
        #expect(!SessionsListRules.marksSeen(nil, isActive: true))
    }
}
