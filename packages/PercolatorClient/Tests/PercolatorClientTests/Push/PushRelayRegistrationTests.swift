import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A relay stand-in: records every request, answers from a script (never the live relay).
final class FakeRelay: Sendable {
    enum Answer: Sendable {
        case ok(id: String, secret: String)
        case status(Int)
        case body(Data)
        case unreachable
    }

    private let state = Mutex<(requests: [URLRequest], answers: [Answer])>(([], []))

    var requests: [URLRequest] { state.withLock { $0.requests } }
    var bodies: [PushRelayRegisterRequest] {
        requests.compactMap { $0.httpBody.flatMap { try? JSONDecoder().decode(PushRelayRegisterRequest.self, from: $0) } }
    }

    func answer(_ answers: Answer...) { state.withLock { $0.answers += answers } }

    var client: PushRelayClient {
        PushRelayClient(origin: URL(string: "https://relay.test")!) { [self] request in
            let answer = state.withLock { state -> Answer in
                state.requests.append(request)
                return state.answers.isEmpty ? .ok(id: "id-default", secret: "s") : state.answers.removeFirst()
            }
            let url = request.url!
            switch answer {
            case .ok(let id, let secret):
                let data = try JSONEncoder().encode(PushRelayRegistered(id: id, secret: secret))
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            case .status(let code):
                return (Data(#"{"error":"x"}"#.utf8), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
            case .body(let data):
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            case .unreachable:
                throw URLError(.notConnectedToInternet)
            }
        }
    }
}

/// A wall clock tests move by hand, alongside a `ManualClock`.
final class TestNow: Sendable {
    private let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var value: Date { date.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
    var closure: @Sendable () -> Date { { [self] in value } }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PushRelayRegistrationTests {
    static let target = PushRelayRegistration.Target(
        relay: "https://relay.test", topic: "com.butitworks.percolator.ios.debug", sandbox: true)
    static let token = Data([0xAB, 0x01, 0xFF])
    static let week: TimeInterval = 7 * 24 * 3600

    let relay = FakeRelay()
    let secrets = InMemorySecretStore()
    let now = TestNow()
    let clock = ManualClock()

    func make(target: PushRelayRegistration.Target = target) -> PushRelayRegistration {
        PushRelayRegistration(target: target, secrets: secrets, client: relay.client, now: now.closure, clock: clock)
    }

    @Test func aFirstTokenRegistersAndKeepsTheIdWithTheSecret() async throws {
        relay.answer(.ok(id: "dev-1", secret: "sec-1"))
        let registration = make()
        #expect(registration.deviceID == nil)
        await registration.tokenReceived(Self.token)
        #expect(registration.deviceID == "dev-1")
        let body = try #require(relay.bodies.first)
        #expect(body == PushRelayRegisterRequest(topic: Self.target.topic, token: "ab01ff", sandbox: true))
        #expect(body.app == "percolator" && body.provider == "apns")
        #expect(relay.requests.first?.url?.absoluteString == "https://relay.test/register")
        #expect(relay.requests.first?.httpMethod == "POST")
        // Stored: a new launch knows the id before APNs answers, and sends nothing for the same token.
        let stored = try #require(try secrets.get(PushRelayRegistration.account))
        let credentials = try JSONDecoder().decode(PushRelayCredentials.self, from: stored)
        #expect(credentials.id == "dev-1" && credentials.secret == "sec-1" && credentials.token == "ab01ff")
        let relaunched = make()
        #expect(relaunched.deviceID == "dev-1")
        await relaunched.tokenReceived(Self.token)
        #expect(relay.requests.count == 1)
    }

    @Test func aNewTokenReRegistersWithTheStoredIdAndSecret() async throws {
        relay.answer(.ok(id: "dev-1", secret: "sec-1"), .ok(id: "dev-1", secret: "sec-2"))
        let registration = make()
        await registration.tokenReceived(Self.token)
        await registration.tokenReceived(Data([0x02]))
        #expect(relay.bodies.count == 2)
        #expect(relay.bodies.last == PushRelayRegisterRequest(
            topic: Self.target.topic, token: "02", sandbox: true, id: "dev-1", secret: "sec-1"))
        #expect(registration.credentials?.secret == "sec-2")
    }

    @Test func aWeekLaterTheSameTokenRegistersAgain() async {
        relay.answer(.ok(id: "dev-1", secret: "sec-1"), .ok(id: "dev-1", secret: "sec-1"))
        let registration = make()
        await registration.tokenReceived(Self.token)
        now.advance(Self.week - 60)
        await registration.registerIfNeeded()
        #expect(relay.requests.count == 1)
        now.advance(60)
        await registration.registerIfNeeded()
        #expect(relay.requests.count == 2)
        #expect(relay.bodies.last?.id == "dev-1")
    }

    @Test func theRunLoopRefreshesWeekly() async {
        relay.answer(.ok(id: "dev-1", secret: "sec-1"), .ok(id: "dev-1", secret: "sec-1"))
        let registration = make()
        await registration.tokenReceived(Self.token)
        let loop = Task { await registration.run() }
        await clock.waitForSleepers(1)
        #expect(relay.requests.count == 1)
        now.advance(Self.week)
        clock.advance(by: .seconds(Self.week))
        _ = await waitFor { relay.requests.count == 2 }
        #expect(relay.requests.count == 2)
        await clock.waitForSleepers(1)
        loop.cancel()
        await loop.value
    }

    @Test func relayErrorsShowAndKeepTheStoredId() async {
        relay.answer(.ok(id: "dev-1", secret: "sec-1"), .status(503), .unreachable, .body(Data("{}".utf8)), .ok(id: "dev-1", secret: "s"))
        let registration = make()
        await registration.tokenReceived(Self.token)
        await registration.tokenReceived(Data([0x02]))
        #expect(registration.relayFailure == .status(503))
        #expect(registration.deviceID == "dev-1")
        await registration.registerIfNeeded()
        guard case .unreachable = registration.relayFailure else {
            Issue.record("expected unreachable, got \(String(describing: registration.relayFailure))")
            return
        }
        await registration.registerIfNeeded()
        #expect(registration.relayFailure == .malformedAnswer)
        // After a failure the loop retries within the hour, not a week.
        #expect(registration.untilDue() == PushRelayRegistration.retryAfterFailure)
        await registration.registerIfNeeded()
        #expect(registration.relayFailure == nil)
        #expect(registration.credentials?.token == "02")
    }

    @Test func anIdTheRelayCantHaveMintedIsMalformed() async {
        relay.answer(.ok(id: "not valid/id", secret: "s"))
        let registration = make()
        await registration.tokenReceived(Self.token)
        #expect(registration.relayFailure == .malformedAnswer)
        #expect(registration.deviceID == nil)
    }

    @Test func anotherRelayOrSandboxRegistersAfreshWithoutTheOldSecret() async {
        relay.answer(.ok(id: "dev-1", secret: "sec-1"), .ok(id: "dev-2", secret: "sec-2"))
        await make().tokenReceived(Self.token)
        let moved = make(target: .init(relay: "https://other.test", topic: Self.target.topic, sandbox: true))
        // Credentials for another relay don't count.
        #expect(moved.deviceID == nil)
        await moved.tokenReceived(Self.token)
        #expect(relay.bodies.last?.id == nil)
        #expect(relay.bodies.last?.secret == nil)
        #expect(moved.deviceID == "dev-2")
    }

    @Test func apnsFailureShowsUntilATokenArrives() async {
        let registration = make()
        registration.apnsFailed("no aps-environment")
        #expect(registration.apnsFailure == "no aps-environment")
        await registration.tokenReceived(Self.token)
        #expect(registration.apnsFailure == nil)
    }

    @Test func hostileStoredCredentialsAreIgnored() async throws {
        try secrets.set(Data("not json".utf8), for: PushRelayRegistration.account)
        #expect(make().deviceID == nil)
        let bad = PushRelayCredentials(
            relay: Self.target.relay, id: "", secret: "s", topic: Self.target.topic, sandbox: true, token: "zz", registeredAt: .now)
        try secrets.set(try JSONEncoder().encode(bad), for: PushRelayRegistration.account)
        #expect(make().deviceID == nil)
    }

    @Test func hexParsing() {
        #expect(Data(hexString: "ab01FF") == Data([0xAB, 0x01, 0xFF]))
        #expect(Data(hexString: "abc") == nil)
        #expect(Data(hexString: "zz") == nil)
        #expect(Data(hexString: "é1") == nil)
    }
}
