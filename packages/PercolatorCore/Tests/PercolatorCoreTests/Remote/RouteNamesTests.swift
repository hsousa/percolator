import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

// Issue #968: routes by name (`<LocalHostName>.local`, the Tailscale MagicDNS name) survive address changes.

@Suite(.timeLimit(.minutes(1))) struct RouteNamesTests {
    private static let names = RouteNames(local: "studio.local", tailscale: "studio.tail1234.ts.net")

    private func listed(_ entries: [(String, String)]) -> [RemoteInterface] {
        InterfaceLister.list(raw: entries.map { .init(name: $0.0, address: $0.1, isUp: true, isLoopback: $0.0.hasPrefix("lo")) })
    }

    // MARK: InvitationURLs

    @Test func eachNameFollowsTheAddressesOfItsNetwork() {
        let interfaces = listed([("en0", "192.168.1.5"), ("en1", "10.0.0.7"), ("utun3", "100.101.1.2"), ("ppp0", "203.0.113.9")])
        let urls = InvitationURLs.build(
            listening: ["192.168.1.5:7777", "10.0.0.7:7777", "100.101.1.2:7777", "203.0.113.9:7777"], interfaces: interfaces,
            names: Self.names
        )
        #expect(urls == [
            "ws://100.101.1.2:7777", "ws://studio.tail1234.ts.net:7777",
            "ws://192.168.1.5:7777", "ws://10.0.0.7:7777", "ws://studio.local:7777",
            "ws://203.0.113.9:7777",
        ])
    }

    @Test func aNameNeedsItsNetworkBound() {
        let lanOnly = InvitationURLs.build(listening: ["192.168.1.5:7777"], interfaces: listed([("en0", "192.168.1.5")]), names: Self.names)
        #expect(lanOnly == ["ws://192.168.1.5:7777", "ws://studio.local:7777"])
        let tailscaleOnly = InvitationURLs.build(listening: ["100.101.1.2:7777"], interfaces: listed([("utun3", "100.101.1.2")]), names: Self.names)
        #expect(tailscaleOnly == ["ws://100.101.1.2:7777", "ws://studio.tail1234.ts.net:7777"])
        #expect(InvitationURLs.build(listening: ["127.0.0.1:7777"], names: Self.names) == ["ws://127.0.0.1:7777"])
        #expect(InvitationURLs.build(listening: ["127.0.0.1:7777"], names: Self.names, includeLoopback: false).isEmpty)
        #expect(InvitationURLs.build(listening: ["203.0.113.9:7777"], names: Self.names) == ["ws://203.0.113.9:7777"])
    }

    @Test func noNamesNoNameRoutes() {
        let urls = InvitationURLs.build(listening: ["192.168.1.5:7777", "100.101.1.2:7777"], names: RouteNames())
        #expect(urls == ["ws://100.101.1.2:7777", "ws://192.168.1.5:7777"])
    }

    @Test func aNameTakesThePortOfItsNetworksFirstAddress() {
        let urls = InvitationURLs.build(listening: ["192.168.1.5:8000", "10.0.0.7:9000"], names: RouteNames(local: "studio.local"))
        #expect(urls == ["ws://192.168.1.5:8000", "ws://10.0.0.7:9000", "ws://studio.local:8000"])
    }

    @Test func namesCountWithinTheCap() {
        let lans = (1...9).map { ("en\($0)", "10.0.0.\($0)") }
        let interfaces = listed(lans + [("utun3", "100.101.1.2")])
        let urls = InvitationURLs.build(listening: ["0.0.0.0:7777"], interfaces: interfaces, names: Self.names)
        #expect(urls.count == InvitationURLs.maxRoutes)
        #expect(Array(urls.prefix(2)) == ["ws://100.101.1.2:7777", "ws://studio.tail1234.ts.net:7777"])
        #expect(!urls.contains("ws://studio.local:7777"))
    }

    // MARK: RouteNameReader

    @Test func localNameAddsTheDomainAndRefusesNonHostnames() {
        #expect(RouteNameReader.localName("Studio") == "Studio.local")
        #expect(RouteNameReader.localName("my-mac-2") == "my-mac-2.local")
        #expect(RouteNameReader.localName(nil) == nil)
        #expect(RouteNameReader.localName("") == nil)
        #expect(RouteNameReader.localName("has space") == nil)
        #expect(RouteNameReader.localName("a/b") == nil)
        #expect(RouteNameReader.localName(String(repeating: "a", count: 64)) == nil)
    }

    /// Trimmed from `tailscale status --json` (fields the reader ignores dropped).
    private static let goldenStatus = Data("""
    {
      "Version": "1.80.0-t1234",
      "BackendState": "Running",
      "TailscaleIPs": ["100.101.1.2", "fd7a:115c:a1e0::1"],
      "Self": {
        "ID": "nABC123",
        "HostName": "Studio",
        "DNSName": "studio.tail1234.ts.net.",
        "OS": "macOS",
        "TailscaleIPs": ["100.101.1.2", "fd7a:115c:a1e0::1"],
        "Online": true
      },
      "MagicDNSSuffix": "tail1234.ts.net",
      "CurrentTailnet": {"Name": "person@example.com", "MagicDNSSuffix": "tail1234.ts.net", "MagicDNSEnabled": true}
    }
    """.utf8)

    @Test func parsesTheMagicDNSNameFromStatusJSON() {
        #expect(RouteNameReader.tailscaleName(statusJSON: Self.goldenStatus) == "studio.tail1234.ts.net")
    }

    @Test(arguments: [
        #"{}"#, #"{"Self": {}}"#, #"{"Self": {"DNSName": ""}}"#, #"{"Self": {"DNSName": "."}}"#, #"{"Self": {"DNSName": 4}}"#,
        #"{"Self": {"DNSName": "bad name.ts.net."}}"#, #"{"Self": {"DNSName": "a..b."}}"#, "not json", #"[]"#,
    ])
    func refusesAStatusWithoutAUsableName(json: String) {
        #expect(RouteNameReader.tailscaleName(statusJSON: Data(json.utf8)) == nil)
    }

    @Test func noCLINoNameAndNothingRuns() async {
        let runner = FakeStatusRunner(.success(CommandResult(status: 0, stdout: String(decoding: Self.goldenStatus, as: UTF8.self), stderr: "")))
        let missing = [URL(filePath: "/nonexistent/percolator-test/tailscale")]
        #expect(await RouteNameReader.tailscaleName(runner: runner, clis: missing) == nil)
        #expect(runner.calls.isEmpty)
    }

    @Test func readsTheNameThroughTheFirstCLIPresent() async {
        let runner = FakeStatusRunner(.success(CommandResult(status: 0, stdout: String(decoding: Self.goldenStatus, as: UTF8.self), stderr: "")))
        let clis = [URL(filePath: "/nonexistent/percolator-test/tailscale"), URL(filePath: "/bin/sh")]
        #expect(await RouteNameReader.tailscaleName(runner: runner, clis: clis) == "studio.tail1234.ts.net")
        #expect(runner.calls == [["/bin/sh", "status", "--json"]])
    }

    @Test func readTakesTheSystemLocalNameAndTheCLIsName() async {
        let runner = FakeStatusRunner(.success(CommandResult(status: 0, stdout: String(decoding: Self.goldenStatus, as: UTF8.self), stderr: "")))
        let names = await RouteNameReader.read(runner: runner, clis: [URL(filePath: "/bin/sh")])
        #expect(names.tailscale == "studio.tail1234.ts.net")
        // Whatever this Mac is called: one label plus `.local`.
        #expect(names.local.map { $0.hasSuffix(".local") && RouteNameReader.localName(String($0.dropLast(6))) == $0 } ?? true)
    }

    @Test func aFailingCLIGivesNoName() async {
        let sh = [URL(filePath: "/bin/sh")]
        let stopped = FakeStatusRunner(.success(CommandResult(status: 1, stdout: "Tailscale is stopped.", stderr: "")))
        #expect(await RouteNameReader.tailscaleName(runner: stopped, clis: sh) == nil)
        let thrown = FakeStatusRunner(.failure(CommandTimedOut(timeout: .seconds(5))))
        #expect(await RouteNameReader.tailscaleName(runner: thrown, clis: sh) == nil)
    }

    // MARK: RemoteService cache

    @Test func welcomeAndInvitationRoutesCarryTheNamesReadLast() async throws {
        let reads = Mutex(0)
        let f = try await RemoteFixture(
            listening: ["192.168.1.5:7777"], listInterfaces: RemoteFixture.lan("192.168.1.5"),
            readRouteNames: {
                reads.withLock { $0 += 1 }
                return RouteNames(local: "studio.local")
            }
        )
        #expect(await f.remote.advertisedRoutes() == ["ws://192.168.1.5:7777"])
        await f.remote.refreshRouteNames()
        #expect(reads.withLock { $0 } == 1)
        #expect(await f.remote.advertisedRoutes() == ["ws://192.168.1.5:7777", "ws://studio.local:7777"])
        let response = await f.remote.handle(.invitationCreate)
        guard case .invitation(let invitation) = response else { throw PeerError.unexpected(String(describing: response)) }
        #expect(try PairingLink.parse(invitation.link).urls == ["ws://192.168.1.5:7777", "ws://studio.local:7777"])
        await f.finish()
    }

    @Test func namesAreNotReadWhileRemoteAccessIsOffAndAreDroppedWhenTurnedOff() async throws {
        let reads = Mutex(0)
        let f = try await RemoteFixture(
            listening: ["192.168.1.5:7777"], bind: ["192.168.1.5"], listInterfaces: RemoteFixture.lan("192.168.1.5"),
            readRouteNames: {
                reads.withLock { $0 += 1 }
                return RouteNames(local: "studio.local")
            }
        )
        await f.remote.refreshRouteNames()
        _ = await f.configure(RemoteConfigureParams(enabled: false))
        await f.remote.refreshRouteNames()
        #expect(reads.withLock { $0 } == 1)
        _ = await f.configure(RemoteConfigureParams(enabled: true))
        // Turning on reads them again.
        #expect(reads.withLock { $0 } == 2)
        await f.remote.recordListener(listening: ["192.168.1.5:7777"], failure: nil, sequence: 5)
        #expect(await f.remote.advertisedRoutes() == ["ws://192.168.1.5:7777", "ws://studio.local:7777"])
        await f.finish()
    }

    @Test func anOlderReadLandingLateIsDropped() async throws {
        let gate = Gate()
        let calls = Mutex(0)
        let f = try await RemoteFixture(
            listening: ["192.168.1.5:7777"], listInterfaces: RemoteFixture.lan("192.168.1.5"),
            readRouteNames: {
                let call = calls.withLock { $0 += 1; return $0 }
                if call == 1 {
                    await gate.wait()
                    return RouteNames(local: "old.local")
                }
                return RouteNames(local: "new.local")
            }
        )
        let first = Task { await f.remote.refreshRouteNames() }
        #expect(await pollUntil { gate.entered == 1 })
        await f.remote.refreshRouteNames()
        gate.open()
        await first.value
        #expect(await f.remote.advertisedRoutes() == ["ws://192.168.1.5:7777", "ws://new.local:7777"])
        await f.finish()
    }
}

/// Answers every run with `result`, recording `[executable, args…]`.
private final class FakeStatusRunner: CommandRunning, Sendable {
    private let result: Result<CommandResult, any Error>
    private let recorded = Mutex<[[String]]>([])
    var calls: [[String]] { recorded.withLock { $0 } }

    init(_ result: Result<CommandResult, any Error>) {
        self.result = result
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        recorded.withLock { $0.append([executable.path] + arguments) }
        return try result.get()
    }
}
