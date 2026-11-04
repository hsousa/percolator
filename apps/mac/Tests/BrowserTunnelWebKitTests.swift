import AppKit
import Foundation
import Network
import PercolatorClient
import PercolatorProtocol
import Testing
import WebKit
@testable import Percolator_Dev

/// A real `WKWebView` (ephemeral data store) loading pages and a WebSocket through a real forward, over real loopback
/// sockets. The host's "localhost" is this Mac's, reached through `LoopbackTunnel` standing in for the daemon.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct BrowserTunnelWebKitTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b")

    @MainActor private final class Rig {
        let tunnel: LoopbackTunnel
        let forwards: PortForwards
        let forwarding: TabForwarding
        let page: BrowserPage
        let reports = Locked<[BrowserUpdateParams]>([])
        let opened = Locked<[URL]>([])
        let visited = Locked<[String]>([])

        /// `sharing` reuses another rig's registry (a tab reopened on the same host).
        init(sharing other: Rig? = nil) {
            let tunnel = other?.tunnel ?? LoopbackTunnel()
            self.tunnel = tunnel
            forwards = other?.forwards ?? PortForwards(source: { tunnel })
            let forwarding = TabForwarding(forwards: forwards)
            self.forwarding = forwarding
            let reports = reports, opened = opened, visited = visited
            page = BrowserPage(
                tabID: BrowserTunnelWebKitTests.tab, dataStore: .nonPersistent(), forwarding: forwarding, hostName: { "Studio" },
                report: { update in reports.withLock { $0.append(update) } },
                visited: { url, _ in visited.withLock { $0.append(url) } },
                openExternally: { url in opened.withLock { $0.append(url) } }
            )
            // As `BrowserTabView.attach` does: the daemon's tab (new, empty) first, so the page's own loads are reported.
            page.follow(BrowserTab(id: BrowserTunnelWebKitTests.tab, url: ""))
        }

        /// Closes the page (its leases) and the registry (no listener outlives the test).
        func finish() async {
            await page.close()
            await forwards.closeAll()
        }
    }

    nonisolated private static let site: @Sendable (LoopbackHTTPServer.Request) -> LoopbackHTTPServer.Reply = { request in
        switch request.path {
        case "/ws": .webSocketEcho
        case "/redirect": .body(Data(), status: 302, headers: ["Location": "http://localhost:\(LoopbackPort.current.value)/final"])
        case "/final": .text("<!doctype html><title>Final</title><p>final", type: "text/html")
        default: .text("<!doctype html><title>Tunnel Page</title><p id=p>hello", type: "text/html; charset=utf-8")
        }
    }

    /// `site` plus form pages that POST to the host's absolute `localhost:<remote port>` (directly, through a 307, into a
    /// popup); `/submit` records what reached the server and titles the page after the method.
    nonisolated private static func formSite(_ log: Locked<[LoopbackHTTPServer.Request]>) -> @Sendable (LoopbackHTTPServer.Request) -> LoopbackHTTPServer.Reply {
        { request in
            let remote = "http://localhost:\(LoopbackPort.current.value)"
            func form(action: String, target: String = "") -> LoopbackHTTPServer.Reply {
                .text(
                    """
                    <!doctype html><title>Form</title>
                    <form id=f method=post action="\(action)" \(target)><input name=a value="1 2"><input name=b value=x></form>
                    """, type: "text/html"
                )
            }
            switch request.path {
            case "/form": return form(action: "\(remote)/submit")
            case "/form307": return form(action: "/redirect307")
            case "/form-blank": return form(action: "\(remote)/submit", target: "target=_blank")
            case "/redirect307": return .body(Data(), status: 307, headers: ["Location": "\(remote)/submit"])
            case "/submit":
                log.withLock { $0.append(request) }
                return .text("<!doctype html><title>Submitted \(request.method)</title>", type: "text/html")
            default: return site(request)
            }
        }
    }

    /// Submits the page's form as the person would (script run by the app counts as a user gesture).
    private func submitForm(_ rig: Rig) async throws {
        _ = try await rig.page.webView.callAsyncJavaScript("document.getElementById('f').submit()", contentWorld: .page)
    }

    private func waitFor(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
    }

    @Test func aRemoteTabLoadsThePageThroughTheForwardAndKeepsTheOriginalURL() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        let original = URL(string: "http://localhost:\(http.port)/")!
        rig.page.open(original)
        try await waitFor("the title") { rig.page.title == "Tunnel Page" }
        // The page shows and reports the original URL; WebKit itself is on the forward's port.
        #expect(rig.page.url == original)
        let loaded = try #require(rig.page.webView.url)
        #expect(loaded.port != Int(http.port))
        #expect(loaded.host() == "localhost")
        #expect(rig.tunnel.openCount >= 1)
        #expect(http.snapshot.requests >= 1)
        let reports = rig.reports.withLock { $0 }
        #expect(!reports.isEmpty, "the person's navigation is reported")
        #expect(reports.allSatisfy { $0.url == original.absoluteString })
        let visited = rig.visited.withLock { $0 }
        #expect(!visited.isEmpty)
        #expect(visited.allSatisfy { !$0.contains(":\(loaded.port ?? 0)") })
        await rig.finish()
    }

    /// The daemon's URL (`follow`) loads through the forward too, and its commit reports nothing (it is the daemon's page):
    /// at most its title, under the daemon's own URL.
    @Test func followingTheDaemonURLLoadsTheForwardAndReportsNoCommit() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        let daemonURL = "http://localhost:\(http.port)/"
        rig.page.follow(BrowserTab(id: Self.tab, url: daemonURL))
        try await waitFor("the title") { rig.page.title == "Tunnel Page" }
        #expect(rig.page.webView.url?.port != Int(http.port))
        // Past the title coalescer's window.
        try await Task.sleep(for: .milliseconds(800))
        let reports = rig.reports.withLock { $0 }
        #expect(reports.allSatisfy { $0.url == daemonURL && $0.title == "Tunnel Page" }, "\(reports)")
        await rig.finish()
    }

    @Test func aWebSocketOpensAndEchoesThroughTheForward() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        rig.page.open(URL(string: "http://localhost:\(http.port)/")!)
        try await waitFor("the page") { rig.page.title == "Tunnel Page" }
        let opensBefore = rig.tunnel.openCount
        let script = """
        return await new Promise((resolve) => {
            const socket = new WebSocket('ws://' + location.host + '/ws');
            socket.onopen = () => socket.send('hot update');
            socket.onmessage = (event) => { resolve(event.data); socket.close(); };
            socket.onerror = () => resolve('error');
            setTimeout(() => resolve('timeout'), 8000);
        });
        """
        let echoed = try await rig.page.webView.callAsyncJavaScript(script, contentWorld: .page) as? String
        #expect(echoed == "hot update")
        #expect(rig.tunnel.openCount > opensBefore, "the socket went through the tunnel")
        await rig.finish()
    }

    @Test func reloadingSurvivesAndHitsTheServerAgain() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        rig.page.open(URL(string: "http://localhost:\(http.port)/")!)
        try await waitFor("the first load") { rig.page.title == "Tunnel Page" }
        let before = http.snapshot.requests
        rig.page.reload()
        try await waitFor("a second request") { http.snapshot.requests > before }
        try await waitFor("the page again") { !rig.page.isLoading && rig.page.title == "Tunnel Page" }
        #expect(rig.page.url == URL(string: "http://localhost:\(http.port)/"))
        await rig.finish()
    }

    /// After the lease is released (tab closed) and taken again (the tab reopened on the same host), the page loads: the
    /// listener is rebuilt.
    @Test func aLeaseReacquiredAfterReleaseLoadsAgain() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let first = Rig()
        first.page.open(URL(string: "http://localhost:\(http.port)/")!)
        try await waitFor("the first load") { first.page.title == "Tunnel Page" }
        let oldLocal = try #require(first.page.webView.url?.port)
        await first.page.close()
        #expect(await first.forwards.activeRemotePorts.isEmpty)
        // The listener is gone with the last lease.
        await #expect(throws: (any Error).self) { _ = try await TunnelProbe.connect(port: UInt16(oldLocal)) }
        let second = Rig(sharing: first)
        second.page.open(URL(string: "http://localhost:\(http.port)/")!)
        try await waitFor("the second load") { second.page.title == "Tunnel Page" }
        #expect(await second.forwards.activeRemotePorts == [http.port])
        await second.finish()
    }

    /// Main-frame redirect to the host's own `localhost:<remote port>` is rewritten to the forward; the page ends up on /final.
    @Test func aServerRedirectToTheRemotePortIsRewrittenToTheForward() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        rig.page.open(URL(string: "http://localhost:\(http.port)/redirect")!)
        try await waitFor("the redirect target") { rig.page.title == "Final" }
        #expect(rig.page.url?.path == "/final")
        #expect(rig.page.url?.port == Int(http.port))
        #expect(rig.page.webView.url?.port != Int(http.port))
        // Reported under the original spelling only.
        let reports = rig.reports.withLock { $0 }
        #expect(!reports.isEmpty)
        #expect(reports.allSatisfy { URL(string: $0.url)?.port == Int(http.port) }, "\(reports)")
        await rig.finish()
    }

    /// Open in Default Browser hands the system the forward URL and the lease stays until the page closes.
    @Test func openInDefaultBrowserUsesTheForwardAndTheLeaseLivesUntilClose() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        rig.page.open(URL(string: "http://localhost:\(http.port)/x")!)
        try await waitFor("the page") { rig.page.title == "Tunnel Page" }
        rig.page.openInDefaultBrowser()
        let handed = try #require(rig.opened.withLock { $0.first })
        #expect(handed.host() == "localhost")
        #expect(handed.port != Int(http.port))
        #expect(handed.path == "/x")
        let localPort = try #require(handed.port)
        let probe = try await TunnelProbe.connect(port: UInt16(localPort))
        probe.close()
        await rig.page.close()
        await #expect(throws: (any Error).self) { _ = try await TunnelProbe.connect(port: UInt16(localPort)) }
        await rig.forwards.closeAll()
    }

    /// Edge: Copy URL copies the original, never the forward.
    @Test func copyURLCopiesTheOriginal() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        rig.page.open(URL(string: "http://localhost:\(http.port)/c")!)
        try await waitFor("the page") { rig.page.title == "Tunnel Page" }
        rig.page.copyURL()
        #expect(NSPasteboard.general.string(forType: .string) == "http://localhost:\(http.port)/c")
        await rig.finish()
    }

    /// Edge: nothing listens at the remote port: the tab shows "Nothing is listening on localhost:<port>" naming the host.
    @Test func aRefusedRemotePortShowsTheNothingListeningPage() async throws {
        let rig = Rig()
        let dead = TunnelProbe.freePort()
        rig.page.open(URL(string: "http://localhost:\(dead)/")!)
        try await waitFor("the failure") { rig.page.failure != nil }
        #expect(rig.page.failure?.title == "Nothing is listening on localhost:\(dead)")
        #expect(rig.page.failure?.detail == "on Studio")
        #expect(rig.page.failure?.url == "http://localhost:\(dead)/", "the failure keeps the original URL")
        await rig.finish()
    }

    /// A main-frame form POST to the host's absolute `localhost:<remote port>` is re-issued through the forward as the
    /// same POST (method, body, headers), not a bare GET; the page keeps the original URL.
    @Test func aFormPostToTheRemotePortReachesTheHostAsThePost() async throws {
        let log = Locked<[LoopbackHTTPServer.Request]>([])
        let http = try await LoopbackHTTPServer.start(Self.formSite(log))
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        rig.page.open(URL(string: "http://localhost:\(http.port)/form")!)
        try await waitFor("the form") { rig.page.title == "Form" && !rig.page.isLoading }
        try await submitForm(rig)
        try await waitFor("the submitted page") { rig.page.title?.hasPrefix("Submitted") == true }
        let request = try #require(log.withLock { $0.last })
        #expect(request.method == "POST")
        #expect(String(decoding: request.body, as: UTF8.self) == "a=1+2&b=x")
        #expect(request.headers["content-type"] == "application/x-www-form-urlencoded")
        #expect(rig.page.title == "Submitted POST")
        #expect(rig.page.url == URL(string: "http://localhost:\(http.port)/submit"))
        #expect(rig.page.webView.url?.port != Int(http.port))
        await rig.finish()
    }

    /// A 307 to the host's absolute `localhost:<remote port>` keeps the POST and its body through the forward.
    @Test func aTemporaryRedirectOfAPostToTheRemotePortKeepsThePost() async throws {
        let log = Locked<[LoopbackHTTPServer.Request]>([])
        let http = try await LoopbackHTTPServer.start(Self.formSite(log))
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        rig.page.open(URL(string: "http://localhost:\(http.port)/form307")!)
        try await waitFor("the form") { rig.page.title == "Form" && !rig.page.isLoading }
        try await submitForm(rig)
        try await waitFor("the submitted page") { rig.page.title?.hasPrefix("Submitted") == true }
        let request = try #require(log.withLock { $0.last })
        #expect(request.method == "POST")
        #expect(String(decoding: request.body, as: UTF8.self) == "a=1+2&b=x")
        #expect(rig.page.url == URL(string: "http://localhost:\(http.port)/submit"))
        #expect(rig.page.webView.url?.port != Int(http.port), "the redirect target went through the forward")
        await rig.finish()
    }

    /// A `target=_blank` form POST to the host's remote port loads in the tab through the forward, still a POST.
    @Test func aBlankTargetFormPostLoadsInTheTabAsThePost() async throws {
        let log = Locked<[LoopbackHTTPServer.Request]>([])
        let http = try await LoopbackHTTPServer.start(Self.formSite(log))
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        rig.page.open(URL(string: "http://localhost:\(http.port)/form-blank")!)
        try await waitFor("the form") { rig.page.title == "Form" && !rig.page.isLoading }
        try await submitForm(rig)
        try await waitFor("the submitted page") { rig.page.title?.hasPrefix("Submitted") == true }
        let request = try #require(log.withLock { $0.last })
        #expect(request.method == "POST")
        #expect(String(decoding: request.body, as: UTF8.self) == "a=1+2&b=x")
        #expect(rig.page.url == URL(string: "http://localhost:\(http.port)/submit"))
        #expect(rig.page.webView.url?.port != Int(http.port))
        await rig.finish()
    }

    /// `window.open` of the host's absolute `localhost:<remote port>` loads in the tab through the forward: WebKit on the
    /// leased local port, the page on the original URL.
    @Test func aPopupToTheRemotePortLoadsInTheTabThroughTheForward() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        rig.page.open(URL(string: "http://localhost:\(http.port)/")!)
        try await waitFor("the page") { rig.page.title == "Tunnel Page" && !rig.page.isLoading }
        let local = try #require(rig.page.webView.url?.port)
        _ = try await rig.page.webView.callAsyncJavaScript(
            "window.open('http://localhost:\(http.port)/final')", contentWorld: .page
        )
        try await waitFor("the popup's page") { rig.page.title == "Final" }
        #expect(rig.page.webView.url?.port == local, "the popup went through the tab's leased local port")
        #expect(rig.page.webView.url?.path == "/final")
        #expect(rig.page.url == URL(string: "http://localhost:\(http.port)/final"))
        await rig.finish()
    }

    /// Two opens in quick succession: the first one's forward, arriving after the second load started, is dropped.
    @Test func aSecondOpenDropsTheFirstsLateForward() async throws {
        let http = try await LoopbackHTTPServer.start(Self.site)
        defer { http.stop() }
        LoopbackPort.current.value = http.port
        let rig = Rig()
        // The first needs a lease (its listener starts); the second, not loopback, loads at once.
        rig.page.open(URL(string: "http://localhost:\(http.port)/")!)
        rig.page.open(URL(string: "about:blank")!)
        try await waitFor("the first lease") { rig.forwarding.lease(for: URL(string: "http://localhost:\(http.port)/")!) != nil }
        try await Task.sleep(for: .milliseconds(500))
        #expect(http.snapshot.requests == 0, "the first URL never loaded")
        #expect(rig.page.webView.url?.absoluteString == "about:blank")
        await rig.finish()
    }

    /// Edge: a page that is not the host's loopback takes no lease (`about:blank` stands for any non-loopback URL; the
    /// classification table is in `RemoteLoopbackRewriteTests`).
    @Test func aNonLoopbackPageTakesNoLease() async throws {
        let rig = Rig()
        rig.page.open(URL(string: "about:blank")!)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await rig.forwards.activeRemotePorts.isEmpty)
        await rig.finish()
    }
}

/// The server's port for the redirect handler (a `@Sendable` closure can't capture the server it is made for).
final class LoopbackPort: Sendable {
    static let current = LoopbackPort()
    private let port = Locked<UInt16>(0)
    var value: UInt16 {
        get { port.withLock { $0 } }
        set { port.withLock { $0 = newValue } }
    }
}

/// A raw connect/close probe and a free-port finder.
enum TunnelProbe {
    final class Connection: Sendable {
        let connection: NWConnection
        init(_ connection: NWConnection) { self.connection = connection }
        func close() { connection.cancel() }
    }

    static func connect(port: UInt16) async throws -> Connection {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let done = Locked(false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if done.claim() { continuation.resume() }
                case .failed(let error), .waiting(let error):
                    if done.claim() {
                        connection.cancel()
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            connection.start(queue: .global())
        }
        return Connection(connection)
    }

    static func freePort() -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(descriptor, $0, &length) }
        }
        return UInt16(bigEndian: address.sin_port)
    }
}
