import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// What a stub host answers for one path.
enum StubReply: Sendable {
    case page(status: Int, headers: [String: String], body: Data)
    case redirect(to: String)
    /// Never answers; `stopLoading` is counted.
    case hang
    /// Sends the response and `body`, then never finishes.
    case stall(headers: [String: String], body: Data)
}

/// In-process fake web server for `StubURLProtocol`. Registered per unique host so parallel tests never collide.
final class StubServer: Sendable {
    private struct State {
        var routes: [String: StubReply] = [:]
        var requests: [URLRequest] = []
        var stops = 0
    }
    private let state = Mutex(State())

    /// Stays registered for the process: hosts are unique per test, and unregistering in `deinit` could race ARC ending
    /// the test's last use of the server before the fetch.
    init(hosts: [String]) {
        StubURLProtocol.register(self, hosts: hosts)
    }

    func route(_ url: String, _ reply: StubReply) {
        state.withLock { $0.routes[Self.key(URL(string: url)!)] = reply }
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }
    var requestedURLs: [String] { requests.compactMap { $0.url?.absoluteString } }
    var stops: Int { state.withLock { $0.stops } }

    fileprivate func handle(_ request: URLRequest) -> StubReply? {
        state.withLock { state in
            state.requests.append(request)
            return request.url.flatMap { state.routes[Self.key($0)] }
        }
    }

    fileprivate func stopped() { state.withLock { $0.stops += 1 } }

    private static func key(_ url: URL) -> String {
        "\(url.host(percentEncoded: false)?.lowercased() ?? "")\(url.path(percentEncoded: true).isEmpty ? "/" : url.path(percentEncoded: true))"
    }
}

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let servers = Mutex<[String: StubServer]>([:])
    static let chunkSize = 64 * 1024

    static func register(_ server: StubServer, hosts: [String]) {
        servers.withLock { map in for host in hosts { map[host.lowercased()] = server } }
    }

    private var server: StubServer? {
        guard let host = request.url?.host(percentEncoded: false)?.lowercased() else { return nil }
        return Self.servers.withLock { $0[host] }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let server, let reply = server.handle(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch reply {
        case let .page(status, headers, body):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            var offset = 0
            while offset < body.count {
                let end = min(offset + Self.chunkSize, body.count)
                client?.urlProtocol(self, didLoad: body.subdata(in: offset..<end))
                offset = end
            }
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(target):
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target]
            )!
            // A URLProtocol must report redirects itself; this routes through the session delegate's redirect callback.
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
        case .hang:
            break
        case let .stall(headers, body):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
        }
    }

    override func stopLoading() { server?.stopped() }
}

@Suite(.timeLimit(.minutes(1))) struct GenericLinkProviderTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let userAgent = "Percolator/9.9 (link preview)"

    /// Unique hosts per test: `a-<id>.example.com`, `b-<id>.example.com`, …
    struct Harness {
        let id = UUID().uuidString.lowercased().prefix(8)
        let server: StubServer

        init() {
            let id = self.id
            server = StubServer(hosts: ["a", "b", "c", "d", "e", "evil"].map { "\($0)-\(id).example.com" })
        }

        func host(_ label: String) -> String { "\(label)-\(id).example.com" }
        func url(_ label: String, _ path: String = "/") -> String { "https://\(host(label))\(path)" }

        /// Budget and session timeouts are generous by default so a loaded test host cannot turn a stubbed (instant) answer
        /// into a timeout; the budget test passes a short one.
        func provider(
            enabled: Bool = true, allowed: Set<String>? = nil, budget: Duration = .seconds(60),
            maxBodyBytes: Int = GenericLinkProvider.maxBodyBytes, isAllowedHost: (@Sendable (String) async -> Bool)? = nil
        ) -> GenericLinkProvider {
            let allowedHosts = allowed ?? Set(["a", "b", "c", "d", "e"].map(host))
            let configuration = GenericLinkProvider.sessionConfiguration()
            configuration.protocolClasses = [StubURLProtocol.self]
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 60
            return GenericLinkProvider(
                enabled: { enabled }, isAllowedHost: isAllowedHost ?? { allowedHosts.contains($0) },
                configuration: configuration, userAgent: GenericLinkProviderTests.userAgent,
                now: { GenericLinkProviderTests.now }, budget: budget, maxBodyBytes: maxBodyBytes
            )
        }
    }

    static func html(_ head: String) -> Data { Data("<!doctype html><html><head>\(head)</head><body>x</body></html>".utf8) }

    static func page(_ body: Data, contentType: String? = "text/html; charset=utf-8", status: Int = 200) -> StubReply {
        .page(status: status, headers: contentType.map { ["Content-Type": $0] } ?? [:], body: body)
    }

    private func expectUnavailable(_ provider: GenericLinkProvider, _ url: String) async {
        do {
            let preview = try await provider.preview(for: URL(string: url)!)
            Issue.record("expected previewUnavailable, got \(String(describing: preview))")
        } catch let error as ProtocolError {
            #expect(error.code == .previewUnavailable)
        } catch {
            Issue.record("expected ProtocolError, got \(error)")
        }
    }

    @Test func sessionConfigurationIsCookieAndCacheFree() {
        let configuration = GenericLinkProvider.sessionConfiguration()
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.timeoutIntervalForRequest == 5)
        #expect(configuration.timeoutIntervalForResource == 5)
        #expect(configuration.httpAdditionalHeaders?["Accept"] as? String == "text/html,application/xhtml+xml")
        #expect(GenericLinkProvider.budget == .seconds(5))
        #expect(GenericLinkProvider.maxBodyBytes == 512 * 1024)
        #expect(GenericLinkProvider.maxRedirects == 3)
    }

    @Test func openGraphPage() async throws {
        let harness = Harness()
        let url = harness.url("a", "/post?id=1")
        harness.server.route(url, Self.page(Self.html("""
            <title>Fallback</title>
            <meta property="og:title" content="Hello &amp; welcome">
            <meta property="og:description" content="A   description.">
            <meta property="og:site_name" content="Example Site">
            <meta name="author" content="Ana">
            """)))
        let preview = try #require(try await harness.provider().preview(for: URL(string: url)!))
        #expect(preview.kind == .generic)
        #expect(preview.url == url)
        #expect(preview.title == "Hello & welcome")
        #expect(preview.detail == "A description.")
        #expect(preview.subtitle == "Example Site")
        #expect(preview.author == "Ana")
        #expect(preview.fetchedAt == Self.now)
    }

    @Test func subtitleFallsBackToHost() async throws {
        let harness = Harness()
        harness.server.route(harness.url("a"), Self.page(Self.html("<title>Plain</title>")))
        let preview = try #require(try await harness.provider().preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "Plain")
        #expect(preview.subtitle == harness.host("a"))
        #expect(preview.detail == nil)
    }

    @Test func requestHeaders() async throws {
        let harness = Harness()
        harness.server.route(harness.url("a"), Self.page(Self.html("<title>T</title>")))
        _ = try await harness.provider().preview(for: URL(string: harness.url("a"))!)
        let request = try #require(harness.server.requests.first)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == Self.userAgent)
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/html,application/xhtml+xml")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.httpMethod == "GET")
    }

    @Test func disabledMakesNoRequest() async {
        let harness = Harness()
        harness.server.route(harness.url("a"), Self.page(Self.html("<title>T</title>")))
        await expectUnavailable(harness.provider(enabled: false), harness.url("a"))
        #expect(harness.server.requests.isEmpty)
    }

    @Test func disallowedHostMakesNoRequest() async {
        let harness = Harness()
        harness.server.route(harness.url("evil"), Self.page(Self.html("<title>T</title>")))
        await expectUnavailable(harness.provider(), harness.url("evil"))
        #expect(harness.server.requests.isEmpty)
    }

    @Test func refusedPortMakesNoRequest() async {
        let harness = Harness()
        let url = "http://\(harness.host("a")):8080/"
        harness.server.route(url, Self.page(Self.html("<title>T</title>")))
        await expectUnavailable(harness.provider(), url)
        #expect(harness.server.requests.isEmpty)
    }

    @Test func followsRedirectToAllowedHost() async throws {
        let harness = Harness()
        let start = harness.url("a", "/start")
        harness.server.route(start, .redirect(to: harness.url("b", "/final")))
        harness.server.route(harness.url("b", "/final"), Self.page(Self.html("<title>Final page</title>")))
        let preview = try #require(try await harness.provider().preview(for: URL(string: start)!))
        #expect(preview.title == "Final page")
        #expect(preview.url == start)
        #expect(preview.subtitle == harness.host("a"))
        #expect(harness.server.requestedURLs == [start, harness.url("b", "/final")])
    }

    @Test func refusesRedirectToDisallowedHost() async {
        let harness = Harness()
        harness.server.route(harness.url("a"), .redirect(to: harness.url("evil", "/x")))
        harness.server.route(harness.url("evil", "/x"), Self.page(Self.html("<title>Evil</title>")))
        await expectUnavailable(harness.provider(), harness.url("a"))
        #expect(harness.server.requestedURLs == [harness.url("a")])
    }

    @Test func refusesRedirectToLocalhost() async {
        let harness = Harness()
        harness.server.route(harness.url("a"), .redirect(to: "http://localhost/"))
        let local = StubServer(hosts: ["localhost"])
        local.route("http://localhost/", Self.page(Self.html("<title>Local</title>")))
        // Allowed by the host check, so only the URL rules can refuse it.
        await expectUnavailable(harness.provider(allowed: [harness.host("a"), "localhost"]), harness.url("a"))
        #expect(harness.server.requestedURLs == [harness.url("a")])
        #expect(local.requests.isEmpty)
    }

    @Test func refusesFourthRedirect() async {
        let harness = Harness()
        let chain = ["a", "b", "c", "d", "e"].map { harness.url($0) }
        for (from, to) in zip(chain, chain.dropFirst()) { harness.server.route(from, .redirect(to: to)) }
        harness.server.route(chain[4], Self.page(Self.html("<title>Too far</title>")))
        await expectUnavailable(harness.provider(), chain[0])
        #expect(harness.server.requestedURLs == Array(chain.prefix(4)))
    }

    @Test func threeRedirectsAreFine() async throws {
        let harness = Harness()
        let chain = ["a", "b", "c", "d"].map { harness.url($0) }
        for (from, to) in zip(chain, chain.dropFirst()) { harness.server.route(from, .redirect(to: to)) }
        harness.server.route(chain[3], Self.page(Self.html("<title>Third</title>")))
        let preview = try #require(try await harness.provider().preview(for: URL(string: chain[0])!))
        #expect(preview.title == "Third")
    }

    @Test func notFound() async {
        let harness = Harness()
        harness.server.route(harness.url("a"), Self.page(Self.html("<title>Missing</title>"), status: 404))
        await expectUnavailable(harness.provider(), harness.url("a"))
    }

    @Test func jsonIsNotHTML() async {
        let harness = Harness()
        harness.server.route(harness.url("a"), Self.page(Data(#"{"title":"x"}"#.utf8), contentType: "application/json"))
        await expectUnavailable(harness.provider(), harness.url("a"))
    }

    @Test func xhtmlIsAccepted() async throws {
        let harness = Harness()
        harness.server.route(harness.url("a"), Self.page(Self.html("<title>X</title>"), contentType: "application/xhtml+xml"))
        let preview = try #require(try await harness.provider().preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "X")
    }

    @Test func noTitle() async {
        let harness = Harness()
        harness.server.route(harness.url("a"), Self.page(Self.html(#"<meta name="description" content="d">"#)))
        await expectUnavailable(harness.provider(), harness.url("a"))
    }

    @Test func largeBodyWithTitleInHead() async throws {
        let harness = Harness()
        var body = Self.html("<title>Big</title>")
        body.append(Data(repeating: UInt8(ascii: "x"), count: 2 * 1024 * 1024))
        harness.server.route(harness.url("a"), Self.page(body))
        let preview = try #require(try await harness.provider().preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "Big")
    }

    @Test func stopsReadingAtBodyCap() async {
        let harness = Harness()
        var body = Data("<html><head>".utf8)
        body.append(Data(repeating: UInt8(ascii: " "), count: 600 * 1024))
        body.append(Data("<title>Too late</title></head></html>".utf8))
        harness.server.route(harness.url("a"), Self.page(body))
        await expectUnavailable(harness.provider(), harness.url("a"))
    }

    @Test func charsetFromHeader() async throws {
        let harness = Harness()
        var body = Data("<html><head><title>caf".utf8)
        body.append(0xE9)
        body.append(Data("</title></head></html>".utf8))
        harness.server.route(harness.url("a"), Self.page(body, contentType: "text/html; charset=iso-8859-1"))
        let preview = try #require(try await harness.provider().preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "caf\u{E9}")
    }

    @Test func charsetFromMeta() async throws {
        let harness = Harness()
        var body = Data(#"<html><head><meta charset="windows-1252"><title>caf"#.utf8)
        body.append(contentsOf: [0xE9, 0x20, 0x80])
        body.append(Data("</title></head></html>".utf8))
        harness.server.route(harness.url("a"), Self.page(body, contentType: "text/html"))
        let preview = try #require(try await harness.provider().preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "caf\u{E9} \u{20AC}")
    }

    @Test func invalidUTF8DecodesLossily() async throws {
        let harness = Harness()
        var body = Data("<html><head><title>caf".utf8)
        body.append(0xE9)
        body.append(Data("</title></head></html>".utf8))
        harness.server.route(harness.url("a"), Self.page(body, contentType: "text/html"))
        let preview = try #require(try await harness.provider().preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "caf\u{FFFD}")
    }

    @Test func hangingServerHitsBudget() async {
        let harness = Harness()
        harness.server.route(harness.url("a"), .hang)
        let clock = ContinuousClock()
        let start = clock.now
        await expectUnavailable(harness.provider(budget: .milliseconds(300)), harness.url("a"))
        // Far below the 60 s session timeout: the budget ended it (slack for a loaded host).
        #expect(clock.now - start < .seconds(30))
        #expect(await Self.eventually { harness.server.stops == 1 })
    }

    @Test func cancellationThrowsCancellationError() async throws {
        let harness = Harness()
        harness.server.route(harness.url("a"), .hang)
        let provider = harness.provider()
        let url = URL(string: harness.url("a"))!
        let task = Task { try await provider.preview(for: url) }
        #expect(await Self.eventually { !harness.server.requests.isEmpty })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await Self.eventually { harness.server.stops == 1 })
    }

    @Test func cancelledBeforeStartThrowsCancellationError() async {
        let harness = Harness()
        harness.server.route(harness.url("a"), Self.page(Self.html("<title>T</title>")))
        let provider = harness.provider()
        let url = URL(string: harness.url("a"))!
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await provider.preview(for: url)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// Records every host the provider asks about; allows only `allowed`.
    final class HostLog: Sendable {
        private let seen = Mutex<[String]>([])
        let allowed: Set<String>
        init(allowed: Set<String>) { self.allowed = allowed }
        var hosts: [String] { seen.withLock { $0 } }
        func check(_ host: String) -> Bool {
            seen.withLock { $0.append(host) }
            return allowed.contains(host)
        }
    }

    @Test func ipv6LiteralReachesTheHostCheckUnbracketed() async {
        let harness = Harness()
        let log = HostLog(allowed: [])
        await expectUnavailable(harness.provider(isAllowedHost: { log.check($0) }), "https://[2606:4700::1]/")
        #expect(log.hosts == ["2606:4700::1"])
    }

    @Test func idnReachesTheHostCheckAsPunycode() async {
        let harness = Harness()
        let log = HostLog(allowed: [])
        await expectUnavailable(harness.provider(isAllowedHost: { log.check($0) }), "https://b\u{FC}cher.example/")
        #expect(log.hosts == ["xn--bcher-kva.example"])
    }

    @Test(arguments: [
        ("https://[2606:4700::1]/", "2606:4700::1"), ("https://b\u{FC}cher.example/", "xn--bcher-kva.example"),
    ])
    func redirectHopHostsAreNormalised(_ target: String, _ expected: String) async {
        let harness = Harness()
        harness.server.route(harness.url("a"), .redirect(to: target))
        let log = HostLog(allowed: [harness.host("a")])
        await expectUnavailable(harness.provider(isAllowedHost: { log.check($0) }), harness.url("a"))
        #expect(log.hosts == [harness.host("a"), expected])
    }

    @Test func unknownHeaderCharsetFallsBackToMeta() {
        var data = Data(#"<meta charset="windows-1252"><title>"#.utf8)
        data.append(0x80)
        #expect(GenericLinkProvider.decode(data, textEncodingName: "bogus").hasSuffix("<title>\u{20AC}"))
    }

    @Test func shortHeadThenStalledBodyReturnsPromptly() async throws {
        let harness = Harness()
        harness.server.route(harness.url("a"), .stall(headers: ["Content-Type": "text/html"], body: Self.html("<title>Quick</title>")))
        let clock = ContinuousClock()
        let start = clock.now
        let preview = try #require(try await harness.provider().preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "Quick")
        #expect(clock.now - start < .seconds(30))  // the 60 s budget never came into it
    }

    @Test func headerIsNotTheEndOfHead() async throws {
        let harness = Harness()
        harness.server.route(harness.url("a"), Self.page(Data("<html><head></header><title>Real</title></head><body>".utf8)))
        let preview = try #require(try await harness.provider().preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "Real")
    }

    @Test func headerDoesNotStopAStalledRead() async {
        let harness = Harness()
        harness.server.route(
            harness.url("a"), .stall(headers: ["Content-Type": "text/html"], body: Data("<head><title>T</title></header> ".utf8))
        )
        await expectUnavailable(harness.provider(budget: .milliseconds(300)), harness.url("a"))
    }

    @Test func headCloseFollowedByWhitespaceCounts() async throws {
        let harness = Harness()
        harness.server.route(
            harness.url("a"), .stall(headers: ["Content-Type": "text/html"], body: Data("<head><title>W</title></HEAD\n".utf8))
        )
        let preview = try #require(try await harness.provider().preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "W")
    }

    @Test func capSplittingAMultiByteCharacterStillDecodes() async throws {
        let harness = Harness()
        let prefix = try #require("<html><head><title>\u{65E5}\u{672C}</title><meta name=\"x\" content=\"".data(using: .shiftJIS))
        var body = prefix
        body.append(try #require(String(repeating: "\u{3042}", count: 64).data(using: .shiftJIS)))
        harness.server.route(harness.url("a"), Self.page(body, contentType: "text/html; charset=shift_jis"))
        // The cap lands inside the first two-byte あ.
        let provider = harness.provider(maxBodyBytes: prefix.count + 1)
        let preview = try #require(try await provider.preview(for: URL(string: harness.url("a"))!))
        #expect(preview.title == "\u{65E5}\u{672C}")
    }

    /// Polls `condition` for up to 20 s (returns as soon as it holds).
    static func eventually(_ condition: @Sendable () -> Bool) async -> Bool {
        for _ in 0..<2000 {
            if condition() { return true }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
        }
        return condition()
    }
}
