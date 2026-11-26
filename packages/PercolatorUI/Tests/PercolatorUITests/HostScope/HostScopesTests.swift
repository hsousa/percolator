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
        weak var removed = scopes.scope(for: connection.ref)
        #expect(removed != nil)
        try await hosts.removeHost(try remoteID(connection))
        #expect(await HostFixtures.eventually { scopes.scope(for: connection.ref) == nil && removed == nil })
    }

    /// Notifications are #438's: the scope's controller asks the daemon for no kind.
    @Test func noNotificationKindIsAskedFor() async throws {
        let hosts = HostFixtures.remoteOnlyHosts()
        let connection = try hosts.addHost(name: "one", url: HostFixtures.url("one"))
        let scopes = scopes(hosts)
        scopes.start()
        let scope = try #require(scopes.scope(for: connection.ref))
        #expect(scope.notifications.isSendingFilter, "the scope is started")
        #expect(await staysFalse(for: .milliseconds(50)) { !scope.store.notifications.filter.kinds.isEmpty })
    }
}
