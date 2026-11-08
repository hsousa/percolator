import Foundation
import PercolatorClient
import Testing
@testable import Percolator_Dev

/// The page's forwarding rules that need no WebKit load (navigation decision, a forward that can't be had).
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserPageForwardingTests {
    private static func remotePage(
        _ forwarding: any BrowserForwarding, hostName: @escaping @MainActor () -> String? = { "Studio" }
    ) -> BrowserPage {
        BrowserPage(
            tabID: BrowserSceneTests.tab, dataStore: .nonPersistent(), forwarding: forwarding, hostName: hostName,
            report: { _ in }, visited: { _, _ in }, openExternally: { _ in }
        )
    }

    /// A local-host page has no forwarding: nothing about its navigation policy or URL mapping changes.
    @Test func aLocalPageHasNoForwardingAndKeepsEveryURL() {
        let page = BrowserPage(tabID: BrowserSceneTests.tab, dataStore: .nonPersistent(), report: { _ in }, visited: { _, _ in }, openExternally: { _ in })
        #expect(page.forwardDecision(for: URL(string: "http://localhost:3000/")!) == .allow)
    }

    @Test func aRemotePageForwardsAMainFrameLoopbackNavigationToAnUnleasedPort() async throws {
        let forwards = PortForwards(source: { nil })
        let forwarding = TabForwarding(forwards: forwards)
        let page = Self.remotePage(forwarding)
        #expect(page.forwardDecision(for: URL(string: "http://localhost:3000/login")!) == .forward(URL(string: "http://localhost:3000/login")!))
        #expect(page.forwardDecision(for: URL(string: "https://example.com/")!) == .allow)
        #expect(page.forwardDecision(for: URL(string: "about:blank")!) == .allow)
        _ = try await forwarding.target(for: URL(string: "http://localhost:3000/")!)
        let local = try #require(forwarding.rewrite.forwards[3000])
        // Once leased, a URL on the local forward port is already forwarded: allowed.
        #expect(page.forwardDecision(for: URL(string: "http://localhost:\(local)/x")!) == .allow)
        await page.close()
        await forwards.closeAll()
    }

    /// Edge: no forward to be had (the registry closed: host removed): the tab says it couldn't reach the host, under the
    /// original URL, and Try Again asks again.
    @Test func aForwardThatCannotBeHadShowsCouldNotReachTheHost() async throws {
        let forwards = PortForwards(source: { nil })
        await forwards.closeAll()
        let page = Self.remotePage(TabForwarding(forwards: forwards))
        page.open(URL(string: "http://localhost:3000/a")!)
        for _ in 0..<200 where page.failure == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(page.failure?.title == "Couldn't reach Studio")
        #expect(page.failure?.url == "http://localhost:3000/a")
        #expect(page.webView.url == nil, "nothing was loaded directly on this Mac's localhost")
        await page.close()
    }

    /// Edge: a forward handed back unrewritten (the original host loopback URL) is never loaded: that would be this Mac's
    /// own port, and `decidePolicyFor` would send it straight back here.
    @Test func aForwardThatComesBackUnrewrittenNeverLoadsThisMacsLoopback() async throws {
        let forwarding = UnrewrittenForwarding()
        let page = Self.remotePage(forwarding)
        page.open(URL(string: "http://localhost:3000/a")!)
        for _ in 0..<200 where page.failure == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(forwarding.targets == [URL(string: "http://localhost:3000/a")!])
        #expect(page.failure?.title == "Couldn't reach Studio")
        #expect(page.failure?.url == "http://localhost:3000/a")
        try await Task.sleep(for: .milliseconds(100))
        #expect(page.webView.url == nil, "nothing was loaded directly on this Mac's localhost")
        await page.close()
    }

    /// #278: a same-port forward (local port == the host's port) loads the original URL as is; the loop guard must not
    /// fire (the lease exists, so it classifies as already forwarded) and no "Couldn't reach" shows.
    @Test func aSamePortNavigationLoadsTheOriginalURLWithoutFailingOrLooping() async throws {
        let port = try Self.freePort()
        let forwards = PortForwards(
            source: { nil },
            settings: { PortForwardSettings(sameLocalPort: true, autoForward: true, denied: PortSet(parsing: ""), fallback: nil) })
        let forwarding = TabForwarding(forwards: forwards)
        let page = Self.remotePage(forwarding)
        let url = URL(string: "http://localhost:\(port)/a")!
        page.open(url)
        for _ in 0..<200 where forwarding.rewrite.forwards[port] == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(forwarding.rewrite.forwards[port] == port)
        #expect(forwarding.classify(url) == .alreadyForwarded)
        #expect(page.forwardDecision(for: url) == .allow)
        try await Task.sleep(for: .milliseconds(300))
        #expect(page.failure?.title != "Couldn't reach Studio")
        #expect(await forwards.activeRemotePorts == [port], "one lease: no navigation loop re-leased anything")
        await page.close()
        await forwards.closeAll()
    }

    private static func freePort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            Issue.record("freePort: socket() failed (errno \(errno))")
            throw POSIXError(.EADDRNOTAVAIL)
        }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard bound == 0, named == 0 else {
            Issue.record("freePort: bind() returned \(bound), getsockname() returned \(named) (errno \(errno))")
            throw POSIXError(.EADDRNOTAVAIL)
        }
        return UInt16(bigEndian: address.sin_port)
    }

    /// Edge: the failure names the host as it is called when the failure shows (renamed since the page was made).
    @Test func theUnreachableFailureNamesTheHostAsItIsCalledNow() async throws {
        let forwards = PortForwards(source: { nil })
        await forwards.closeAll()
        let name = Locked("Studio")
        let page = Self.remotePage(TabForwarding(forwards: forwards), hostName: { name.withLock { $0 } })
        name.withLock { $0 = "Lab" }
        page.open(URL(string: "http://localhost:3000/a")!)
        for _ in 0..<200 where page.failure == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(page.failure?.title == "Couldn't reach Lab")
        await page.close()
    }
}

/// A forwarding whose target is the original URL itself (as if the rewrite gave up).
@MainActor private final class UnrewrittenForwarding: BrowserForwarding {
    private(set) var targets: [URL] = []
    func target(for url: URL) async throws -> URL {
        targets.append(url)
        return url
    }
    func original(_ url: URL) -> URL { url }
    func classify(_ url: URL) -> RemoteLoopbackRewrite.Navigation {
        RemoteLoopbackRewrite.remotePort(of: url).map { .forward(remotePort: $0) } ?? .direct
    }
    func isRefused(_ originalURL: URL) -> Bool { false }
    func isForwardStopped(_ originalURL: URL) -> Bool { false }
    func release() async {}
}
