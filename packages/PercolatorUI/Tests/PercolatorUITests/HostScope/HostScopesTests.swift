import Foundation
import PercolatorProtocol
@testable import PercolatorClient
@testable import PercolatorUI
import Testing

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostScopesTests {
    private func scopes(_ hosts: HostsStore, viewing: ViewingWindows = ViewingWindows()) -> HostScopes {
        HostScopes(hosts: hosts, isUITesting: true, viewing: viewing)
    }

    private func remoteID(_ connection: HostConnection) throws -> String {
        guard case .remote(let id) = connection.ref else { throw ClientError.connectionClosed }
        return id
    }

    @Test func startMakesAScopeForEveryHost() throws {
        let hosts = HostFixtures.remoteOnlyHosts()
        let first = try hosts.addHost(name: "one", url: HostFixtures.url("one"))
        let scopes = scopes(hosts)
        scopes.start()
        let scope = try #require(scopes.scope(for: first.ref))
        #expect(scope.connection === first)
        #expect(scope.isCurrent)
        #expect(scopes.scope(for: .local) == nil, "no local daemon, no local scope")
    }

    @Test func aHostAddedLaterGetsItsScope() async throws {
        let hosts = HostFixtures.remoteOnlyHosts()
        let scopes = scopes(hosts)
        scopes.start()
        let added = try hosts.addHost(name: "one", url: HostFixtures.url("one"))
        #expect(await HostFixtures.eventually { scopes.scope(for: added.ref)?.connection === added })
    }

    @Test func aHostWhoseStoreIsReplacedGetsANewScope() async throws {
        let hosts = HostFixtures.remoteOnlyHosts()
        let connection = try hosts.addHost(name: "one", url: HostFixtures.url("one"))
        let scopes = scopes(hosts)
        scopes.start()
        let before = try #require(scopes.scope(for: connection.ref))
        try await hosts.updateHost(try remoteID(connection), url: HostFixtures.url("moved"))
        #expect(await HostFixtures.eventually {
            guard let after = scopes.scope(for: connection.ref) else { return false }
            return after !== before && after.isCurrent
        })
    }

    @Test func aRenameKeepsTheScope() async throws {
        let hosts = HostFixtures.remoteOnlyHosts()
        let connection = try hosts.addHost(name: "one", url: HostFixtures.url("one"))
        let scopes = scopes(hosts)
        scopes.start()
        let before = try #require(scopes.scope(for: connection.ref))
        try await hosts.updateHost(try remoteID(connection), name: "renamed")
        scopes.reconcile()
        #expect(scopes.scope(for: connection.ref) === before)
    }

    @Test func aRemovedHostsScopeGoesAndNothingKeepsIt() async throws {
        let hosts = HostFixtures.remoteOnlyHosts()
        let connection = try hosts.addHost(name: "one", url: HostFixtures.url("one"))
        let scopes = scopes(hosts)
        scopes.start()
        weak let removed = scopes.scope(for: connection.ref)
        #expect(removed != nil)
        try await hosts.removeHost(try remoteID(connection))
        #expect(await HostFixtures.eventually { scopes.scope(for: connection.ref) == nil && removed == nil })
    }

    /// #438: each host's kinds come from the app (the phone's settings), so a muted host asks for none.
    @Test func eachHostAsksForTheKindsTheAppGivesIt() async throws {
        let hosts = HostFixtures.remoteOnlyHosts()
        let loud = try hosts.addHost(name: "loud", url: HostFixtures.url("loud"))
        let muted = try hosts.addHost(name: "muted", url: HostFixtures.url("muted"))
        let scopes = HostScopes(
            hosts: hosts, isUITesting: true, viewing: ViewingWindows(),
            kinds: { $0.ref == loud.ref ? [.waiting, .finished] : [] })
        scopes.start()
        let loudScope = try #require(scopes.scope(for: loud.ref))
        let mutedScope = try #require(scopes.scope(for: muted.ref))
        #expect(await HostFixtures.eventually { Set(loudScope.store.notifications.filter.kinds) == [.waiting, .finished] })
        #expect(await staysFalse(for: .milliseconds(50)) { !mutedScope.store.notifications.filter.kinds.isEmpty })
    }

    /// The app's centre reaches every scope, those made later too; a removed host's delivered notifications go.
    @Test func theCentreReachesEveryScopeAndARemovedHostsNotificationsGo() async throws {
        let hosts = HostFixtures.remoteOnlyHosts()
        let first = try hosts.addHost(name: "one", url: HostFixtures.url("one"))
        let scopes = scopes(hosts)
        scopes.start()
        let center = FakeCenter()
        scopes.useCenter(center)
        #expect(scopes.scope(for: first.ref)?.notifications.center as? FakeCenter === center)
        let later = try hosts.addHost(name: "two", url: HostFixtures.url("two"))
        #expect(await HostFixtures.eventually { scopes.scope(for: later.ref)?.notifications.center as? FakeCenter === center })
        try await hosts.removeHost(try remoteID(first))
        #expect(await HostFixtures.eventually { center.removedHosts == [first.ref] })
    }
}
