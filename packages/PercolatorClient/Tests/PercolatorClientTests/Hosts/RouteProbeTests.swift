import Foundation
import Network
import Synchronization
import Testing
@testable import PercolatorClient

/// What an invitation's routes are (#433): Tailscale, the local network, or another address, and whether each answers.
@Suite(.timeLimit(.minutes(1))) struct RouteProbeTests {
    // MARK: Kind

    @Test(arguments: [
        ("ws://100.64.0.2:7420", RouteKind.tailscale),
        ("ws://100.127.255.254:7420", .tailscale),
        ("wss://studio.tail4e2a.ts.net:7420", .tailscale),
        ("ws://STUDIO.TAIL4E2A.TS.NET", .tailscale),
        ("ws://[fd7a:115c:a1e0::1]:7420", .tailscale),
        ("ws://192.168.1.20:7420", .localNetwork),
        ("ws://10.0.0.9:7420", .localNetwork),
        ("ws://172.16.4.1:7420", .localNetwork),
        ("ws://172.31.255.1:7420", .localNetwork),
        ("ws://169.254.3.3:7420", .localNetwork),
        ("ws://studio.local:7420", .localNetwork),
        ("ws://[fe80::1]:7420", .localNetwork),
        ("ws://[fd12:3456::1]:7420", .localNetwork),
        ("ws://100.128.0.1:7420", .other),
        ("ws://100.63.255.255:7420", .other),
        ("ws://172.32.0.1:7420", .other),
        ("wss://studio.example.com", .other),
        ("ws://8.8.8.8:7420", .other),
        ("ws://[2001:db8::1]:7420", .other),
        ("ws://ts.net.example.com", .other),
    ])
    func classifies(_ text: String, _ kind: RouteKind) throws {
        #expect(RouteKind(url: try #require(URL(string: text))) == kind)
    }

    @Test func aURLWithoutAHostIsOther() throws {
        #expect(RouteKind(url: try #require(URL(string: "ws:"))) == .other)
    }

    // MARK: Probing before consent (#532)

    /// Only addresses no stranger on the internet can answer are probed before the person taps Pair: a `*.ts.net` name
    /// may be a public Funnel host, any other name or public address may be the link's author.
    @Test(arguments: [
        ("ws://10.0.0.5:7420", true),
        ("ws://192.168.1.4:7420", true),
        ("ws://169.254.1.1:7420", true),
        ("ws://100.64.0.2:7420", true),
        ("ws://127.0.0.1:7420", true),
        ("ws://127.9.9.9:7420", true),
        ("ws://[::1]:7420", true),
        ("ws://[fe80::1]:7420", true),
        ("ws://[fd7a:115c:a1e0::1]:7420", true),
        ("ws://studio.local:7420", true),
        ("ws://STUDIO.LOCAL:7420", true),
        ("ws://localhost:7420", true),
        ("ws://studio.tail1234.ts.net:7420", false),
        ("wss://example.com", false),
        ("ws://8.8.8.8:7420", false),
        ("ws://[2001:db8::1]:7420", false),
        ("ws://local:7420", false),
        ("ws://studio.local.example.com:7420", false),
        ("ws:", false),
    ])
    func probesUnaskedOnlyPrivateAddresses(_ text: String, _ expected: Bool) throws {
        #expect(RouteKind.probesUnasked(try #require(URL(string: text))) == expected)
    }

    // MARK: Endpoint

    @Test func theEndpointDefaultsThePortByScheme() throws {
        #expect(RouteProbe.endpoint(try #require(URL(string: "ws://a.local"))) == RouteProbe.Endpoint(host: "a.local", port: 80))
        #expect(RouteProbe.endpoint(try #require(URL(string: "wss://a.example.com"))) == RouteProbe.Endpoint(host: "a.example.com", port: 443))
        #expect(RouteProbe.endpoint(try #require(URL(string: "ws://[fe80::1]:7420"))) == RouteProbe.Endpoint(host: "fe80::1", port: 7420))
        #expect(RouteProbe.endpoint(try #require(URL(string: "ws:"))) == nil)
    }

    // MARK: Probe

    @Test func answersWhatTheConnectAnswers() async throws {
        let probe = RouteProbe(timeout: .seconds(3), clock: ManualClock()) { endpoint in endpoint.host == "up" }
        let urls = try ["ws://up:1", "ws://down:1", "ws:"].map { try #require(URL(string: $0)) }
        #expect(await probe.reachable(urls) == [true, false, false])
    }

    @Test func aConnectPastTheTimeoutIsUnreachable() async throws {
        let clock = ManualClock()
        let probe = RouteProbe(timeout: .seconds(3), clock: clock) { _ in
            try? await Task.sleep(for: .seconds(3600))
            return !Task.isCancelled
        }
        let url = try #require(URL(string: "ws://slow:1"))
        async let answer = probe.reachable(url)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(3))
        #expect(await answer == false)
    }

    /// A TCP connect still under way when its task is cancelled (the timeout won) answers false at once.
    @Test func aCancelledTCPConnectAnswersFalse() async {
        // TEST-NET-1: never answers, so the connect is still preparing when cancelled.
        let answer = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await RouteProbe.tcp(RouteProbe.Endpoint(host: "192.0.2.1", port: 7420)) }
            group.cancelAll()
            return await group.next() ?? true
        }
        #expect(answer == false)
    }

    @Test func refusalsEndTheWaitButOtherWaitsDoNot() {
        #expect(RouteProbe.isRefusal(.posix(.ECONNREFUSED)))
        #expect(RouteProbe.isRefusal(.posix(.EHOSTUNREACH)))
        #expect(!RouteProbe.isRefusal(.posix(.EPERM)), "e.g. Local Network access not decided yet")
        #expect(!RouteProbe.isRefusal(.dns(-65554)))
    }

    /// #789: a loopback probe pins its local endpoint (an unpinned loopback dial can fail `EADDRINUSE` under churn).
    @Test func onlyALoopbackProbePinsItsLocalEndpoint() {
        #expect(RouteProbe.parameters(forHost: "127.0.0.1").requiredLocalEndpoint == .hostPort(host: .ipv4(.loopback), port: .any))
        #expect(RouteProbe.parameters(forHost: "::1").requiredLocalEndpoint == .hostPort(host: .ipv6(.loopback), port: .any))
        #expect(RouteProbe.parameters(forHost: "192.168.1.20").requiredLocalEndpoint == nil)
        #expect(RouteProbe.parameters(forHost: "studio.local").requiredLocalEndpoint == nil)
    }

    @Test func aRealListenerAnswersAndAClosedPortDoesNot() async throws {
        let holder = try await LocalPortHolder()
        defer { holder.release() }
        let probe = RouteProbe(timeout: .seconds(10))
        #expect(await probe.reachable(try #require(URL(string: "ws://127.0.0.1:\(holder.port)"))))
        #expect(await !probe.reachable(try #require(URL(string: "ws://127.0.0.1:\(LocalPortHolder.refusingPort)"))))
    }
}
