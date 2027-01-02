import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing

/// #1411: `<scheme>://open?remote=`, resolving a remote over hosts, and a pending remote link waiting for hosts.
@MainActor @Suite(.timeLimit(.minutes(1))) struct GitRemoteRouteTests {
    static let scheme = "percolator-dev"
    static let key = RemoteKey(parsing: "hsousa/percolator")!
    static let request = RemoteRequest(parsing: "hsousa/percolator")!

    static func project(_ host: String, _ local: String, _ name: String, remote: String?) -> Project {
        Project(
            id: ProjectID(host: HostID(rawValue: host), local: local), name: name, path: "/\(local)", isGitRepository: true,
            remotes: remote.map { [GitRemote(name: "origin", url: $0)] } ?? [])
    }

    // MARK: Route

    @Test func anOpenURLRoundTripsEverySpelling() {
        for remote in ["hsousa/percolator", "git@github.com:hsousa/percolator.git", "https://github.com/hsousa/percolator/issues/1411"] {
            let url = AppURLRoute.openRemoteURL(remote, scheme: Self.scheme)
            #expect(AppURLRoute.parse(url, localHost: nil, scheme: Self.scheme) == .openRemote(RemoteRequest(parsing: remote)!), "\(remote)")
            #expect(RemoteRequest(parsing: remote)?.key == Self.key)
        }
        let raw = URL(string: "percolator-dev://open?remote=git%40github.com%3Ahsousa%2Fpercolator.git")!
        #expect(AppURLRoute.parse(raw, localHost: HostID(rawValue: "mac"), scheme: Self.scheme)
            == .openRemote(RemoteRequest(parsing: "git@github.com:hsousa/percolator.git")!))
    }

    @Test func aMalformedOpenURLIsIgnored() {
        for text in [
            "percolator-dev://open", "percolator-dev://open?remote=", "percolator-dev://open?remote=nope",
            "percolator-dev://open?remote=o/r&remote=a/b", "percolator-dev://open?repo=o/r", "percolator-dev://open?remote=o/r&x=1",
            "percolator://open?remote=o/r", "percolator-dev://open?remote=%2Flocal%2Fpath", "percolator-dev://open?remote=o%0A/r",
            "percolator-dev://open?remote=" + String(repeating: "a", count: GitRemote.maxURLLength) + "/r",
        ] {
            #expect(AppURLRoute.parse(URL(string: text)!, localHost: nil, scheme: Self.scheme) == .ignored, "\(text.prefix(60))")
        }
    }

    // MARK: Resolve

    @Test func oneMatchAcrossHostsIsUsed() {
        let mine = Self.project("mac", "a", "Percolator", remote: "git@github.com:hsousa/percolator.git")
        let hosts = [
            GitRemoteRoute.HostProjects(host: .local, projects: [mine, Self.project("mac", "b", "Other", remote: "o/r")]),
            GitRemoteRoute.HostProjects(host: .remote("studio"), projects: [Self.project("studio", "c", "X", remote: nil)]),
        ]
        #expect(GitRemoteRoute.resolve(Self.key, hosts: hosts) == .one(RemoteMatch(host: .local, project: mine)))
    }

    @Test func severalMatchesListEveryHostInHostOrder() {
        let local = Self.project("mac", "a", "Zeta", remote: "hsousa/percolator")
        let studio = Self.project("studio", "c", "Alpha", remote: "https://github.com/hsousa/percolator")
        let hosts = [
            GitRemoteRoute.HostProjects(host: .local, projects: [local]),
            GitRemoteRoute.HostProjects(host: .remote("studio"), projects: [studio]),
        ]
        #expect(GitRemoteRoute.resolve(Self.key, hosts: hosts) == .several([
            RemoteMatch(host: .local, project: local), RemoteMatch(host: .remote("studio"), project: studio),
        ]))
    }

    @Test func noMatchOffersEveryConnectedHost() {
        let hosts = [
            GitRemoteRoute.HostProjects(host: .local, projects: [Self.project("mac", "a", "A", remote: "o/r")]),
            GitRemoteRoute.HostProjects(host: .remote("studio"), projects: []),
        ]
        #expect(GitRemoteRoute.resolve(Self.key, hosts: hosts) == .none(addOn: [.local, .remote("studio")]))
        #expect(GitRemoteRoute.resolve(Self.key, hosts: []) == .none(addOn: []))
    }

    /// A request from host A never lands on host B, even when only B has the repository.
    @Test func anOriginHostSearchesAndAddsOnlyThere() {
        let onB = Self.project("studio", "c", "P", remote: "hsousa/percolator")
        let onA = Self.project("mac", "a", "P", remote: "hsousa/percolator")
        let onlyB = [
            GitRemoteRoute.HostProjects(host: .local, projects: []), GitRemoteRoute.HostProjects(host: .remote("studio"), projects: [onB]),
        ]
        #expect(GitRemoteRoute.resolve(Self.key, hosts: onlyB, origin: .local) == .none(addOn: [.local]))
        let both = [
            GitRemoteRoute.HostProjects(host: .local, projects: [onA]), GitRemoteRoute.HostProjects(host: .remote("studio"), projects: [onB]),
        ]
        #expect(GitRemoteRoute.resolve(Self.key, hosts: both, origin: .local) == .one(RemoteMatch(host: .local, project: onA)))
        // An origin that isn't connected still never falls through to another host.
        #expect(GitRemoteRoute.resolve(Self.key, hosts: [both[1]], origin: .local) == .none(addOn: [.local]))
    }

    /// #1726: what Clone is filled in with keeps the spelling asked for, and never a credential.
    @Test(arguments: [
        ("Acme/Widgets", "https://github.com/Acme/Widgets"), ("git@github.com:Acme/Widgets.git", "git@github.com:Acme/Widgets.git"),
        ("https://github.com/Acme/Widgets/issues/12", "https://github.com/Acme/Widgets"),
        ("https://me:secret@github.com/Acme/Widgets", "https://github.com/acme/widgets"),
    ])
    func aRemoteRequestKeepsItsAddress(raw: String, address: String) {
        #expect(RemoteRequest(parsing: raw)?.address == address)
        #expect(RemoteRequest(parsing: raw)?.key == RemoteKey(parsing: "acme/widgets"))
    }

    // MARK: Pending

    @Test func aRemoteWaitsForHostsToSettle() {
        let routes = PendingRoutes(clock: ManualClock())
        routes.requestRemote(Self.request)
        #expect(routes.takeRemote(hostsSettled: false) == nil)
        #expect(routes.remote == Self.request)
        #expect(routes.takeRemote(hostsSettled: true) == Self.request)
        #expect(routes.takeRemote(hostsSettled: true) == nil)
    }

    @Test func aRemoteResolvesAnywayOnceTheWaitRunsOut() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        routes.requestRemote(Self.request)
        await clock.waitForSleepers(1)
        clock.advance(by: routes.remoteWait - .seconds(1))
        await Task.yield()
        #expect(!routes.remoteWaitOver)
        clock.advance(by: .seconds(1))
        while !routes.remoteWaitOver, !Task.isCancelled { await Task.yield() }
        #expect(routes.takeRemote(hostsSettled: false) == Self.request)
        #expect(!routes.remoteWaitOver)
    }

    @Test func aNewerRemoteReplacesTheOldAndRestartsTheWait() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        routes.requestRemote(Self.request)
        await clock.waitForSleepers(1)
        let other = RemoteRequest(parsing: "o/r")!
        routes.requestRemote(other)
        await clock.waitForSleepers(1)
        #expect(routes.remote == other)
        #expect(routes.takeRemote(hostsSettled: true) == other)
        #expect(clock.sleeperCount == 0, "taking cancels the wait")
    }

    /// A link no window took within `remoteLifetime` is dropped: it never pops up out of nowhere later.
    @Test func anUntakenRemoteIsDroppedAfterItsLifetime() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock, remoteWait: .seconds(10), remoteLifetime: .seconds(30))
        routes.requestRemote(Self.request)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(10))
        while !routes.remoteWaitOver, !Task.isCancelled { await Task.yield() }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(19))
        await Task.yield()
        #expect(routes.remote == Self.request)
        clock.advance(by: .seconds(1))
        while routes.remote != nil, !Task.isCancelled { await Task.yield() }
        #expect(!routes.remoteWaitOver)
        #expect(routes.takeRemote(hostsSettled: true) == nil)
    }
}
