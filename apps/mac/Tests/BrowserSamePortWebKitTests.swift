import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
import WebKit
@testable import Percolator_Dev

/// Same-port forwarding (#278) in a real `WKWebView`: the host's page on `:A` calls its API on `:B` by absolute
/// `http://localhost:B`. Two `LoopbackHTTPServer`s stand in for the host's servers; `LoopbackTunnel` renumbers A and B to
/// their real ports, so A and B are free on this Mac and the forwards can bind them. `AutoForwarders` is fed `{B}` by a
/// fake port source, as the session's discovered ports.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct BrowserSamePortWebKitTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b")
    static let session = SessionID(host: host, local: "s")
    nonisolated static let samePort = PortForwardSettings(
        sameLocalPort: true, autoForward: true, denied: PortSet(parsing: ""), fallback: nil)

    /// One follow per session; `send` yields a ports snapshot.
    @MainActor private final class FakePorts: AutoForwardPortSource {
        private var continuations: [SessionID: AsyncStream<Set<UInt16>>.Continuation] = [:]

        func follow(_ session: SessionID) -> AutoForwardFollow {
            let (stream, continuation) = AsyncStream.makeStream(of: Set<UInt16>.self)
            continuations[session] = continuation
            return AutoForwardFollow(ports: stream) { continuation.finish() }
        }

        func send(_ ports: Set<UInt16>, to session: SessionID) { continuations[session]?.yield(ports) }
    }

    @MainActor private final class Rig {
        let forwards: PortForwards
        let auto: AutoForwarders
        let ports = FakePorts()
        let forwarding: TabForwarding
        let page: BrowserPage
        let reports = Locked<[BrowserUpdateParams]>([])

        init(map: [UInt16: UInt16]) {
            let tunnel = LoopbackTunnel(map: map)
            forwards = PortForwards(source: { tunnel }, settings: { BrowserSamePortWebKitTests.samePort })
            auto = AutoForwarders(forwards: forwards, ports: ports, settings: { BrowserSamePortWebKitTests.samePort })
            let forwarding = TabForwarding(forwards: forwards, autoForward: auto.hold(session: BrowserSamePortWebKitTests.session))
            self.forwarding = forwarding
            let reports = reports
            page = BrowserPage(
                tabID: BrowserSamePortWebKitTests.tab, dataStore: .nonPersistent(), forwarding: forwarding, hostName: { "Studio" },
                report: { update in reports.withLock { $0.append(update) } },
                visited: { _, _ in }, openExternally: { _ in }
            )
            page.follow(BrowserTab(id: BrowserSamePortWebKitTests.tab, url: ""))
        }

        func finish() async {
            await page.close()
            await auto.closeAll()
            await forwards.closeAll()
        }
    }

    /// The host's page: fetches `http://localhost:<api>/ping` and titles itself after the answer.
    nonisolated private static func page(api: Locked<UInt16>) -> @Sendable (LoopbackHTTPServer.Request) -> LoopbackHTTPServer.Reply {
        { _ in
            let port = api.withLock { $0 }
            return .text(
                """
                <!doctype html><title>Loading</title><script>
                fetch('http://localhost:\(port)/ping').then((r) => r.text())
                    .then((t) => { document.title = 'api:' + t; }, () => { document.title = 'failed'; });
                </script>
                """, type: "text/html; charset=utf-8"
            )
        }
    }

    nonisolated private static func api(_ answer: String) -> @Sendable (LoopbackHTTPServer.Request) -> LoopbackHTTPServer.Reply {
        { _ in .text(answer, headers: ["Access-Control-Allow-Origin": "*"]) }
    }

    /// A port free on this Mac now, other than `except`.
    private func freePort(except: Set<UInt16> = []) -> UInt16 {
        while true {
            let port = TunnelProbe.freePort()
            if port != 0, !except.contains(port) { return port }
        }
    }

    private func waitFor(_ what: String, _ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<1500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
    }

    @Test func aPageOnItsOwnPortReachesTheHostsAPIOnAnotherSamePort() async throws {
        let apiPort = Locked<UInt16>(0)
        let pageServer = try await LoopbackHTTPServer.start(Self.page(api: apiPort))
        defer { pageServer.stop() }
        let apiServer = try await LoopbackHTTPServer.start(Self.api("pong"))
        defer { apiServer.stop() }
        let a = freePort()
        let b = freePort(except: [a])
        apiPort.withLock { $0 = b }
        let rig = Rig(map: [a: pageServer.port, b: apiServer.port])
        rig.ports.send([b], to: Self.session)
        try await waitFor("the API's auto-forward") { await rig.forwards.activeRemotePorts == [b] }
        let original = URL(string: "http://localhost:\(a)/")!
        rig.page.open(original)
        try await waitFor("the API's answer") { rig.page.title == "api:pong" || rig.page.title == "failed" }
        #expect(rig.page.title == "api:pong")
        #expect(apiServer.snapshot.requests == 1)
        // Same port: WebKit is on the host's own URL, and the page shows, reports and maps back the original.
        #expect(rig.forwarding.lease(for: original)?.isSamePort == true)
        #expect(rig.page.webView.url == original)
        #expect(rig.page.url == original)
        #expect(rig.forwarding.original(try #require(rig.page.webView.url)) == original)
        let reports = rig.reports.withLock { $0 }
        #expect(!reports.isEmpty)
        #expect(reports.allSatisfy { $0.url == original.absoluteString }, "\(reports)")
        await rig.finish()
    }

    /// Pinned limitation: B is taken on this Mac, so B's forward falls back to another local port; the page still asks
    /// `http://localhost:B` (not rewritten) and reaches this Mac's holder of B, never the host's API.
    @Test func anAPIPortTakenOnThisMacFallsBackAndThePagesFetchHitsTheLocalHolder() async throws {
        let apiPort = Locked<UInt16>(0)
        let pageServer = try await LoopbackHTTPServer.start(Self.page(api: apiPort))
        defer { pageServer.stop() }
        let apiServer = try await LoopbackHTTPServer.start(Self.api("pong"))
        defer { apiServer.stop() }
        let holder = try await LoopbackHTTPServer.start(Self.api("holder"))
        defer { holder.stop() }
        let a = freePort()
        let b = holder.port
        apiPort.withLock { $0 = b }
        let rig = Rig(map: [a: pageServer.port, b: apiServer.port])
        rig.ports.send([b], to: Self.session)
        try await waitFor("the API's auto-forward") { await rig.forwards.activeRemotePorts == [b] }
        let original = URL(string: "http://localhost:\(a)/")!
        rig.page.open(original)
        try await waitFor("the fetch's end") { rig.page.title == "api:holder" || rig.page.title == "api:pong" || rig.page.title == "failed" }
        #expect(rig.page.url == original, "the page itself loads")
        #expect(rig.page.webView.url == original)
        #expect(rig.page.title == "api:holder")
        #expect(holder.snapshot.requests == 1)
        #expect(apiServer.snapshot.requests == 0, "the host's API is not reached")
        await rig.finish()
    }
}
