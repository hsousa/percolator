import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// The iOS pairing sheet's rules (#433): scan or paste → confirm (host, key, routes, this device's name) → pair.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PairingSheetModelTests {
    typealias F = HostFixtures
    typealias P = HostPairingTests

    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func text(_ link: PairingLink = P.link()) throws -> String { try link.formatted() }

    /// Saved device names, in order.
    final class Saved: Sendable {
        private let names = Mutex<[String]>([])
        var value: [String] { names.withLock { $0 } }
        func save(_ name: String) { names.withLock { $0.append(name) } }
    }

    static func model(
        _ hosts: HostsStore, saved: Saved = Saved(), probe: RouteProbe = RouteProbe(clock: ManualClock()) { $0.host == "100.64.0.2" },
        clock: ManualClock = ManualClock()
    ) -> PairingSheetModel {
        let model = PairingSheetModel(
            hosts: hosts, scheme: PairingLink.debugScheme, device: "iPhone", probe: probe, clock: clock, saveDeviceName: { saved.save($0) }
        )
        model.now = { now }
        return model
    }

    static func identityHosts(_ host: P.FakeHost) -> HostsStore { P.hosts(host) }

    // MARK: Scan

    @Test func startsScanning() {
        let model = Self.model(P.hosts(P.FakeHost()))
        #expect(model.screen == .scan)
        #expect(model.scanMessage == nil)
    }

    @Test func aScannedLinkOpensConfirm() throws {
        let model = Self.model(P.hosts(P.FakeHost()))
        model.scanned(try Self.text())
        guard case .confirm(let preview) = model.screen else {
            Issue.record("expected confirm, got \(model.screen)")
            return
        }
        #expect(preview.defaultName == "Studio")
        #expect(model.routes.map(\.kind) == [.localNetwork, .tailscale])
        #expect(model.routes.map(\.address) == ["studio.local:7420", "100.64.0.2:7420"])
        #expect(model.routes.map(\.reachability) == [.checking, .checking])
    }

    @Test func anEmptyCodeChangesNothing() {
        let model = Self.model(P.hosts(P.FakeHost()))
        model.scanned("  ")
        #expect(model.screen == .scan)
        #expect(model.scanMessage == nil)
    }

    /// The registry refuses the add (a route another host already has): back to scanning with why.
    @Test func aRefusedAddGoesBackToScanningWithWhy() throws {
        let hosts = P.hosts(P.FakeHost())
        try hosts.addHost(name: "Other", url: URL(string: "ws://studio.local:7420")!)
        let model = Self.model(hosts)
        model.scanned(try Self.text())
        #expect(model.routes.map(\.id) == model.routes.map(\.url))
        model.pair()
        #expect(model.screen == .scan)
        #expect(model.scanMessage == ErrorMessage.text(for: HostRegistryError.duplicateURL))
        #expect(hosts.remotes.count == 1)
    }

    @Test func aCodeThatIsNotAPairingLinkKeepsScanningAndSaysSo() {
        let model = Self.model(P.hosts(P.FakeHost()))
        model.scanned("https://example.com/menu")
        #expect(model.screen == .scan)
        #expect(model.scanMessage == PairingSheetModel.Message.notAPairingCode)
    }

    @Test func aLinkForTheOtherBuildKeepsScanningWithWhy() throws {
        let model = Self.model(P.hosts(P.FakeHost()))
        let release = try Self.text(PairingLink(
            scheme: PairingLink.releaseScheme, hostKey: P.key, token: P.token, expiresAt: .distantFuture, hostName: "Studio",
            urls: ["ws://studio.local:7420"]))
        model.scanned(release)
        #expect(model.screen == .scan)
        #expect(model.scanMessage == InvitationLinkInput.wrongBuild(link: PairingLink.releaseScheme))
        // The next good scan clears it.
        model.scanned(try Self.text())
        #expect(model.scanMessage == nil)
    }

    // MARK: Paste

    @Test func pasteShowsWhyAndContinuesOnlyWithAGoodLink() throws {
        let model = Self.model(P.hosts(P.FakeHost()))
        model.showPaste()
        #expect(model.screen == .paste)
        #expect(!model.canContinue)
        model.pasteText = "percolator-dev://nope"
        #expect(model.pasteInput.error != nil)
        #expect(!model.canContinue)
        model.pasteText = try Self.text()
        #expect(model.canContinue)
        model.continueFromPaste()
        if case .confirm = model.screen {} else { Issue.record("expected confirm") }
        model.back()
        #expect(model.screen == .scan)
    }

    @Test func anOpenedURLConfirmsAtOnceOrShowsWhyInPaste() throws {
        let model = Self.model(P.hosts(P.FakeHost()))
        model.open(url: "percolator-dev://pair?v=1&k=short")
        #expect(model.screen == .paste)
        #expect(model.pasteInput.error == InvitationLinkInput.message(for: .invalidHostKey, scheme: PairingLink.debugScheme))
        model.open(url: try Self.text())
        if case .confirm = model.screen {} else { Issue.record("expected confirm") }
    }

    // MARK: Routes

    @Test func routesAreCheckedAndAStaleCheckIsDropped() async throws {
        let model = Self.model(P.hosts(P.FakeHost()))
        model.scanned(try Self.text())
        await model.checkRoutes()
        #expect(model.routes.map(\.reachability) == [.unreachable, .reachable])
        // A check for a link no longer shown changes nothing.
        let other = try Self.text(P.link(token: Data(repeating: 0x09, count: InvitationProofs.tokenLength), urls: ["ws://100.64.0.2:1"]))
        model.scanned(other)
        #expect(model.routes.map(\.reachability) == [.checking])
    }

    /// A route that didn't answer is checked again (the first try may race the Local Network prompt) until all answer.
    @Test func unansweredRoutesAreCheckedAgain() async throws {
        let up = Mutex<Set<String>>(["100.64.0.2"])
        let clock = ManualClock()
        let probe = RouteProbe(clock: ManualClock()) { endpoint in up.withLock { $0.contains(endpoint.host) } }
        let model = Self.model(P.hosts(P.FakeHost()), probe: probe, clock: clock)
        model.scanned(try Self.text())
        async let watching: Void = model.watchRoutes(every: .seconds(5))
        await clock.waitForSleepers(1)
        #expect(model.routes.map(\.reachability) == [.unreachable, .reachable])
        up.withLock { _ = $0.insert("studio.local") }
        clock.advance(by: .seconds(5))
        await watching
        #expect(model.routes.map(\.reachability) == [.reachable, .reachable])
        #expect(clock.sleeperCount == 0, "all answered: no more checks")
    }

    /// Every endpoint a probe was asked to connect to (routes are probed together: order not kept).
    final class Probed: Sendable {
        private let hosts = Mutex<[String]>([])
        var value: [String] { hosts.withLock { $0 } }
        func record(_ host: String) { hosts.withLock { $0.append(host) } }
    }

    static func recordingProbe(_ probed: Probed, up: Set<String> = []) -> RouteProbe {
        RouteProbe(clock: ManualClock()) { endpoint in
            probed.record(endpoint.host)
            return up.contains(endpoint.host)
        }
    }

    /// A hostile link's own address is never connected to before the person taps Pair (#532): the connect would tell
    /// its author this device's IP and that it runs Percolator.
    @Test func aPublicRouteIsNeverProbedBeforePair() async throws {
        let probed = Probed()
        let clock = ManualClock()
        let model = Self.model(P.hosts(P.FakeHost()), probe: Self.recordingProbe(probed), clock: clock)
        model.scanned(try Self.text(P.link(urls: ["ws://attacker.example.com:9", "ws://studio.tail1.ts.net:7420"])))
        await model.watchRoutes(every: .seconds(5))
        #expect(probed.value.isEmpty)
        #expect(model.routes.map(\.reachability) == [.notChecked, .notChecked])
        #expect(clock.sleeperCount == 0, "nothing to check: no retries")
    }

    @Test func onlyPrivateRoutesOfAMixedLinkAreProbed() async throws {
        let probed = Probed()
        let probe = Self.recordingProbe(probed, up: ["127.0.0.1"])
        let model = Self.model(P.hosts(P.FakeHost()), probe: probe)
        model.scanned(try Self.text(P.link(urls: ["ws://8.8.8.8:7420", "ws://127.0.0.1:7420", "ws://192.168.1.4:7420"])))
        await model.checkRoutes()
        #expect(Set(probed.value) == ["127.0.0.1", "192.168.1.4"])
        #expect(model.routes.map(\.reachability) == [.notChecked, .reachable, .unreachable])
    }

    /// Unchecked routes never keep the watch going: it ends once every probed route answered.
    @Test func theWatchEndsOnceEveryProbedRouteAnswers() async throws {
        let probed = Probed()
        let clock = ManualClock()
        let probe = Self.recordingProbe(probed, up: ["100.64.0.2"])
        let model = Self.model(P.hosts(P.FakeHost()), probe: probe, clock: clock)
        model.scanned(try Self.text(P.link(urls: ["wss://example.com", "ws://100.64.0.2:7420"])))
        await model.watchRoutes(every: .seconds(5))
        #expect(model.routes.map(\.reachability) == [.notChecked, .reachable])
        #expect(probed.value == ["100.64.0.2"])
        #expect(clock.sleeperCount == 0)
    }

    // MARK: Going back

    /// The camera still sees the code it just read: going back must not confirm it again at once.
    @Test func backIgnoresTheCodeItLeftUntilAnotherIsScanned() throws {
        let model = Self.model(P.hosts(P.FakeHost()))
        let text = try Self.text()
        model.scanned(text)
        model.back()
        model.scanned(text)
        #expect(model.screen == .scan)
        model.scanned("https://example.com")
        model.scanned(text)
        if case .confirm = model.screen {} else { Issue.record("a code scanned again after another one confirms") }
    }

    @Test func scanAgainIgnoresTheCodeThatFailed() async throws {
        let hosts = P.hosts(P.FakeHost(.fail(RemoteInvitationError.used)))
        let model = Self.model(hosts)
        let text = try Self.text()
        model.scanned(text)
        model.pair()
        #expect(await F.eventually { if case .failed = model.screen { true } else { false } })
        model.scanAgain()
        model.scanned(" \(text)\n")
        #expect(model.screen == .scan)
    }

    /// A fresh link opened while a failure shows replaces it.
    @Test func anOpenedLinkReplacesAFailure() async throws {
        let hosts = P.hosts(P.FakeHost(.fail(RemoteInvitationError.expired)))
        let model = Self.model(hosts)
        model.scanned(try Self.text())
        model.pair()
        #expect(await F.eventually { if case .failed = model.screen { true } else { false } })
        model.open(url: try Self.text(P.link(token: Data(repeating: 0x0a, count: InvitationProofs.tokenLength))))
        if case .confirm = model.screen {} else { Issue.record("expected confirm, got \(model.screen)") }
    }

    @Test func aDamagedLinkWithWhitespaceSaysWhatIsDamaged() {
        let model = Self.model(P.hosts(P.FakeHost()))
        model.scanned("\n percolator-dev://pair?v=1&k=short")
        #expect(model.scanMessage == InvitationLinkInput.message(for: .invalidHostKey, scheme: PairingLink.debugScheme))
    }

    // MARK: Pair

    @Test func pairingSavesTheNameAndConnects() async throws {
        let host = P.FakeHost()
        let hosts = P.hosts(host)
        let saved = Saved()
        let model = Self.model(hosts, saved: saved)
        model.deviceName = "  Kitchen iPad "
        model.scanned(try Self.text())
        #expect(model.canPair)
        model.pair()
        #expect(saved.value == ["Kitchen iPad"])
        #expect(model.screen == .pairing)
        #expect(await F.eventually { model.screen == .connected })
        #expect(hosts.remotes.map(\.name) == ["Studio"])
        await hosts.stopAll()
    }

    @Test func aBlankNameCannotPair() throws {
        let model = Self.model(P.hosts(P.FakeHost()))
        model.scanned(try Self.text())
        model.deviceName = "   "
        #expect(!model.canPair)
        model.pair()
        if case .confirm = model.screen {} else { Issue.record("expected confirm") }
    }

    @Test func aNewHostGetsAUniqueName() async throws {
        let host = P.FakeHost(.unreachable)
        let hosts = P.hosts(host)
        try hosts.addHost(name: "studio", url: URL(string: "wss://other.example.com")!)
        let model = Self.model(hosts)
        model.scanned(try Self.text())
        model.pair()
        #expect(hosts.remotes.map(\.name) == ["studio", "Studio 2"])
        await model.cancel()
        #expect(hosts.remotes.map(\.name) == ["studio"])
    }

    @Test func aKnownHostIsSaidAndReinvited() async throws {
        let host = P.FakeHost()
        let hosts = P.hosts(host)
        let known = try await P.paired(hosts)
        let model = Self.model(hosts)
        model.scanned(try Self.text())
        #expect(model.knownHostName == "Studio")
        model.pair()
        #expect(await F.eventually { model.screen == .connected })
        #expect(hosts.remotes.map(\.ref) == [known.ref])
        await hosts.stopAll()
    }

    @Test func aFailureOffersScanAgain() async throws {
        let hosts = P.hosts(P.FakeHost(.fail(RemoteInvitationError.used)))
        let model = Self.model(hosts)
        model.scanned(try Self.text())
        model.pair()
        #expect(await F.eventually { if case .failed(let m) = model.screen { m.hasPrefix("Already used.") } else { false } })
        #expect(await F.eventually { hosts.remotes.isEmpty })
        model.scanAgain()
        #expect(model.screen == .scan)
    }

    @Test func unreachableThenTryAgain() async throws {
        let host = P.FakeHost(.unreachable)
        let hosts = P.hosts(host)
        let model = Self.model(hosts)
        model.scanned(try Self.text())
        model.pair()
        #expect(await F.eventually { if case .unreachable = model.screen { true } else { false } })
        host.answer = .connect
        await model.retry()
        #expect(await F.eventually { model.screen == .connected })
        await hosts.stopAll()
    }

    @Test func scansAreIgnoredWhilePairing() throws {
        let hosts = P.hosts(P.FakeHost(.unreachable))
        let model = Self.model(hosts)
        model.scanned(try Self.text())
        model.pair()
        model.scanned("https://example.com")
        model.open(url: "percolator-dev://x")
        #expect(model.screen == .pairing)
    }

    @Test(arguments: [
        ("Studio", ["studio"], "Studio 2"),
        ("Studio", ["Studio", "Studio 2"], "Studio 3"),
        ("Studio", ["Mini"], "Studio"),
        ("", [], "Host"),
    ])
    func uniqueNames(_ base: String, _ existing: [String], _ expected: String) {
        #expect(PairingSheetModel.uniqueName(base, existing: existing) == expected)
    }
}
