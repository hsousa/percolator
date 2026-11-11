import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A host in one line (iOS hosts list, #430): connected with its live sessions, still connecting, or waiting on the
/// person.
@Suite(.timeLimit(.minutes(1))) struct HostSummaryTests {
    static let host = HostID(rawValue: "h")

    static func session(_ name: String, status: SessionStatus) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: host, local: name), projectID: ProjectID(host: host, local: "p"), name: name, workspace: .root,
            status: status, agents: [], terminals: [], createdAt: created, lastActivityAt: created)
    }

    @Test func connectedCountsSessionsThatAreNotArchived() {
        let sessions = [
            Self.session("a", status: .idle), Self.session("b", status: .running), Self.session("c", status: .archived),
            Self.session("d", status: .missing),
        ]
        #expect(HostSummary(status: .connected, sessions: sessions) == .connected(sessions: 3))
        #expect(HostSummary(status: .connected, sessions: []) == .connected(sessions: 0))
    }

    @Test func connectingIgnoresTheLastSnapshotsSessions() {
        #expect(HostSummary(status: .connecting, sessions: [Self.session("a", status: .idle)]) == .connecting)
    }

    @Test(arguments: [
        RemoteHostStatus.awaitingPairing(PairingInfo(id: "p", code: "123456", expiresAt: Date(timeIntervalSince1970: 0))),
        .hostKeyChanged(expected: "a", actual: "b"), .pairingDenied,
        .pairingExpired, .pairingCodeMismatch, .notAuthorized, .versionMismatch, .invitationExpired, .invitationUsed,
        .invitationInvalid, .deviceKeyUnusable,
    ])
    func everythingElseNeedsThePerson(status: RemoteHostStatus) {
        #expect(HostSummary(status: status, sessions: [Self.session("a", status: .idle)]) == .needsAttention)
    }

    /// A host's summary follows its connection: connecting until the hello, then its store's sessions.
    @MainActor @Test func aConnectionsSummaryFollowsItsStore() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let sessions = [HostFixtures.session("s", host: "a"), HostFixtures.session("t", host: "a")]
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", sessions: sessions, seq: 1)))
        let hosts = HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
        let connection = try #require(hosts.connection(for: a.ref))
        #expect(connection.summary == .connecting)
        hosts.startAll()
        await waitUntil { connection.summary == .connected(sessions: 2) }
        #expect(connection.summary == .connected(sessions: 2))
    }
}
