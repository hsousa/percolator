import Foundation
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers
@testable import PercolatorCore

/// The guarded fetch of a panel's picture (#1663, ADR 0071): https to public hosts only, also after a redirect, and a login
/// only for its own host.
@Suite(.timeLimit(.minutes(1))) struct PanelImageFetcherTests {
    struct Harness {
        let id = UUID().uuidString.lowercased().prefix(8)
        let server: StubServer
        let picture: Data

        init() throws {
            let id = self.id
            server = StubServer(hosts: ["a", "b", "lan", "gone"].map { "\($0)-\(id).example.com" })
            picture = try PanelImagePictureTests.encoded(.png)
        }

        func host(_ label: String) -> String { "\(label)-\(id).example.com" }
        func url(_ label: String, _ path: String = "/i.png") -> String { "https://\(host(label))\(path)" }

        func fetcher(clock: any Clock<Duration> = ContinuousClock(), limit: Int = PanelImageFetcher.maxDownload) -> PanelImageFetcher {
            let configuration = PanelImageFetcher.sessionConfiguration()
            configuration.protocolClasses = [StubURLProtocol.self]
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 60
            let (lan, gone) = (host("lan"), host("gone"))
            return PanelImageFetcher(
                userAgent: "Test/1", reach: { $0 == lan ? .refused : $0 == gone ? .unresolved : .isPublic }, configuration: configuration,
                clock: clock, downloadLimit: limit)
        }

        func serve(_ url: String) {
            server.route(url, .page(status: 200, headers: ["Content-Type": "text/plain"], body: picture))
        }

        func problem(_ url: String, headers: [String: String] = [:], limit: Int = PanelImageFetcher.maxDownload) async -> PanelImageProblem? {
            do {
                _ = try await fetcher(limit: limit).fetch(URL(string: url)!, headers: headers)
                return nil
            } catch {
                return error as? PanelImageProblem
            }
        }
    }

    private static let isPrivate = PanelImageProblem.refused(PanelImageFetcher.privateMessage)

    @Test func aPictureIsJudgedByItsBytesAndAskedForAnonymously() async throws {
        let h = try Harness()
        h.serve(h.url("a"))
        #expect(try await h.fetcher().fetch(URL(string: h.url("a"))!) == h.picture)
        let request = try #require(h.server.requests.first)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Test/1")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil && request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Referer") == nil)
    }

    @Test func addressesThatArentPublicHTTPSAreNeverAsked() async throws {
        let h = try Harness()
        #expect(await h.problem(h.url("lan")) == Self.isPrivate)
        #expect(await h.problem("https://localhost/i.png") == Self.isPrivate)
        #expect(await h.problem("https://nas.local/i.png") == Self.isPrivate)
        #expect(await h.problem("http://\(h.host("a"))/i.png") == .refused(PanelImageFetcher.addressMessage))
        #expect(await h.problem("https://\(h.host("a")):8443/i.png") == .refused(PanelImageFetcher.addressMessage))
        guard case .failed = await h.problem(h.url("gone")) else { return #expect(Bool(false), "an unknown name can be tried again") }
        #expect(h.server.requests.isEmpty)
    }

    /// The real address check, over literal addresses (nothing is looked up or asked).
    @Test(arguments: ["127.0.0.1", "10.0.0.1", "192.168.1.1", "169.254.169.254", "100.64.0.1", "[::1]", "[fd00::1]", "[::ffff:127.0.0.1]"])
    func privateLiteralsAreRefused(host: String) async throws {
        let refusal = await PanelImageFetcher.refusal(of: try #require(URL(string: "https://\(host)/i.png"))) { await AddressPolicy.reach($0) }
        #expect(refusal == Self.isPrivate)
    }

    @Test func aRedirectIsCheckedLikeTheAddress() async throws {
        let h = try Harness()
        h.serve(h.url("b"))
        h.serve(h.url("lan"))
        h.server.route(h.url("a", "/ok"), .redirect(to: h.url("b")))
        #expect(await h.problem(h.url("a", "/ok")) == nil)
        h.server.route(h.url("a", "/lan"), .redirect(to: h.url("lan")))
        #expect(await h.problem(h.url("a", "/lan")) == Self.isPrivate)
        h.server.route(h.url("a", "/http"), .redirect(to: "http://\(h.host("b"))/i.png"))
        #expect(await h.problem(h.url("a", "/http")) == .refused(PanelImageFetcher.addressMessage))
        h.server.route(h.url("a", "/loop"), .redirect(to: h.url("a", "/loop")))
        guard case .failed = await h.problem(h.url("a", "/loop")) else { return #expect(Bool(false), "endless redirects end") }
        #expect(!h.server.requestedURLs.contains(h.url("lan")))
    }

    @Test func aPanelsHeadersGoToItsAddresssHostOnly() async throws {
        let h = try Harness()
        let login = ["Authorization": "token secret", "X-Key": "k"]
        h.server.route(h.url("a", "/1"), .redirect(to: h.url("a", "/2")))
        h.server.route(h.url("a", "/2"), .redirect(to: h.url("b", "/3")))
        // Back at the first host: they don't come back, or another host could aim them.
        h.server.route(h.url("b", "/3"), .redirect(to: h.url("a", "/4")))
        h.serve(h.url("a", "/4"))
        #expect(await h.problem(h.url("a", "/1"), headers: login) == nil)
        #expect(h.server.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["token secret", "token secret", nil, nil])
        #expect(h.server.requests.map { $0.value(forHTTPHeaderField: "X-Key") } == ["k", "k", nil, nil])
        #expect(h.server.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == "Test/1" })
    }

    @Test func aBadAnswerSaysWhy() async throws {
        let h = try Harness()
        h.server.route(h.url("a", "/404"), .page(status: 404, headers: [:], body: Data("no".utf8)))
        #expect(await h.problem(h.url("a", "/404")) == .failed("Its server answered 404"))
        h.server.route(h.url("a", "/html"), .page(status: 200, headers: ["Content-Type": "image/png"], body: Data("<html>".utf8)))
        guard case .failed = await h.problem(h.url("a", "/html")) else { return #expect(Bool(false), "a page isn't a picture") }
        h.server.route(h.url("a", "/big"), .page(status: 200, headers: [:], body: Data(count: 4096)))
        #expect(await h.problem(h.url("a", "/big"), limit: 1024) == .failed("It's too large"))
        // Past the 512 bytes URLSession may hold back to sniff a type.
        h.server.route(h.url("a", "/says-big"), .stall(headers: ["Content-Length": "4096", "Content-Type": "image/png"], body: Data(count: 600)))
        #expect(await h.problem(h.url("a", "/says-big"), limit: 1024) == .failed("It's too large"))
    }

    @Test func aServerThatNeverAnswersTimesOut() async throws {
        let h = try Harness()
        h.server.route(h.url("a"), .hang)
        let clock = ManualClock()
        let fetcher = h.fetcher(clock: clock)
        let task = Task { try await fetcher.fetch(URL(string: h.url("a"))!) }
        _ = await waitFor { !h.server.requests.isEmpty && clock.sleeperCount > 0 }
        clock.advance(by: PanelImageFetcher.budget)
        await #expect(throws: PanelImageProblem.failed("It took too long")) { try await task.value }
    }

    @Test func leavingEndsTheDownload() async throws {
        let h = try Harness()
        h.server.route(h.url("a"), .hang)
        let fetcher = h.fetcher()
        let task = Task { try await fetcher.fetch(URL(string: h.url("a"))!) }
        _ = await waitFor { !h.server.requests.isEmpty }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        _ = await waitFor { h.server.stops == 1 }
    }
}
