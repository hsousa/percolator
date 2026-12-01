import Foundation
import Observation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The connected app keeps the extension's per-host needs-you counts and the badge current (#1129).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PushBadgeSyncTests {
    /// Observable: `waitUntil` re-checks on a badge change (written after the counts).
    @MainActor @Observable final class Badges {
        var values: [Int] = []
    }

    static func waiting(_ name: String, host: String) -> Session {
        var session = HostFixtures.session(name, host: host, status: .waiting)
        session.agents[0].pendingRequest = PendingRequestSummary(requestID: "r-\(name)", kind: .approval, tool: "Bash")
        return session
    }

    @Test func connectedHostsWriteTheirCountsAndTheBadgeIsTheSum() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let linkA = ScriptedLink(welcome: HostFixtures.welcome(
            host: "a", sessions: [Self.waiting("one", host: "a"), Self.waiting("two", host: "a")], seq: 1))
        let linkB = ScriptedLink(welcome: HostFixtures.welcome(host: "b", sessions: [Self.waiting("three", host: "b")], seq: 1))
        harness.box.connector(a.id).enqueue(linkA)
        harness.box.connector(b.id).enqueue(linkB)
        let hosts = HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
        let defaults = PushBadgeCountsTests.defaults()
        let counts = PushBadgeCounts(defaults: defaults)
        // A count from an earlier run for a host since removed, and one for A before it connects.
        counts.record(5, host: "h-gone", sentAt: nil)
        counts.record(9, host: a.id, sentAt: nil)
        let badges = Badges()
        let sync = PushBadgeSync(hosts: hosts, counts: counts) { badges.values.append($0) }
        sync.start()
        // Not connected yet: A's last known count stands, the removed host's goes.
        #expect(counts.counts == [a.id: 9])
        #expect(badges.values.last == 9)

        hosts.startAll()
        await waitUntil { badges.values.last == 3 }
        #expect(counts.counts == [a.id: 2, b.id: 1])

        // An answered request lowers it.
        var answered = Self.waiting("three", host: "b")
        answered.status = .idle
        answered.agents[0].pendingRequest = nil
        linkB.emit(2, .sessionUpserted(answered))
        await waitUntil { badges.values.last == 2 }
        #expect(counts.counts[b.id] == nil)

        // A removed host's count is dropped.
        try await hosts.removeHost(a.id)
        await waitUntil { badges.values.last == 0 }
        #expect(counts.counts.isEmpty)
        sync.stop()
    }
}
