import Foundation
import PercolatorClient
import Testing
@testable import Percolator_Dev

/// The page's forwarding rules that need no WebKit load (navigation decision, a forward that can't be had).
@MainActor @Suite struct BrowserPageForwardingTests {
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
