import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// The queue's booted simulators (ADR 0044): the requests and what `shown` changes on.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotQueueSimulatorTests {
    private static func sim(_ reason: BootedSimulatorReason, footprint: UInt64 = 2_310_000_000, used: Double = 0, cpu: Double = 1) -> BootedSimulator {
        BootedSimulator(
            udid: "U1", name: "iPhone", outside: false, reason: reason, lastUsedAt: Date(timeIntervalSince1970: used),
            nextShutdownAt: Date(timeIntervalSince1970: used + 60), footprintBytes: footprint, processes: Int(cpu) + 200, cpuPercent: cpu)
    }

    private static func snapshot(_ revision: UInt64, _ sim: BootedSimulator) -> SlotSnapshot {
        SlotSnapshot(revision: revision, pools: [], jobs: [], simulators: [sim], simulatorCap: 4)
    }

    private static func queue(_ source: FakeSlotSource?) -> SlotQueue {
        SlotQueue(source: { source }, backoff: .standard, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
    }

    @Test func shutDownAndKeepReachTheDaemonAndRefusalsThrow() async throws {
        let source = FakeSlotSource()
        let queue = Self.queue(source)
        try await queue.shutDownSimulator("U1")
        try await queue.keepSimulator("U2", minutes: 30)
        #expect(source.shutDown == ["U1"])
        #expect(source.kept == ["U2 30"])
        source.simulatorError = ProtocolError(code: .notFound, message: "gone")
        await #expect(throws: ProtocolError.self) { try await queue.shutDownSimulator("U1") }
        await #expect(throws: ProtocolError.self) { try await queue.keepSimulator("U1") }
    }

    @Test func withoutAConnectionTheyThrow() async {
        let queue = Self.queue(nil)
        await #expect(throws: ClientError.self) { try await queue.shutDownSimulator("U1") }
        await #expect(throws: ClientError.self) { try await queue.keepSimulator("U1") }
    }

    @Test func shownIgnoresWhatNoRowDraws() {
        let queue = Self.queue(nil)
        queue.apply(Self.snapshot(1, Self.sim(.live)))
        let first = queue.shown
        #expect(first.simulators?.first?.footprintBytes == 2_300_000_000)
        queue.apply(Self.snapshot(2, Self.sim(.live, footprint: 2_340_000_000, used: 5, cpu: 9)))
        #expect(queue.shown == first)
        #expect(queue.snapshot.revision == 2)
        var detailOnly = Self.sim(.live)
        detailOnly.keptAt = Date(timeIntervalSince1970: 1)
        detailOnly.nextShutdownOverCap = true
        queue.apply(Self.snapshot(3, detailOnly))
        #expect(queue.shown == first)
        queue.apply(Self.snapshot(4, Self.sim(.live, footprint: 2_900_000_000)))
        #expect(queue.shown.simulators?.first?.footprintBytes == 2_900_000_000)
    }

    /// The rows and the card mark it (#1573).
    @Test func shownKeepsSinceWhenASimulatorIsBusy() {
        let queue = Self.queue(nil)
        var busy = Self.sim(.live)
        busy.highCPUSince = Date(timeIntervalSince1970: 1)
        queue.apply(Self.snapshot(1, busy))
        #expect(queue.shown.simulators?.first?.highCPUSince == busy.highCPUSince)
        #expect(queue.shown.simulators?.first?.cpuPercent == nil)
    }

    @Test func smallFootprintsKeepTheirMegabytesAndTheTotalSumsBeforeRounding() {
        let queue = Self.queue(nil)
        queue.apply(Self.snapshot(1, Self.sim(.idle, footprint: 440_400_000)))
        #expect(queue.shown.simulators?.first?.footprintBytes == 440_000_000)
        let six = (0..<6).map { BootedSimulator(udid: "\($0)", name: "i", outside: false, reason: .idle, footprintBytes: 1_040_000_000) }
        queue.apply(SlotSnapshot(revision: 2, pools: [], jobs: [], simulators: six))
        #expect(queue.simulatorFootprint == 6_200_000_000)
        queue.apply(SlotSnapshot(revision: 3, pools: [], jobs: []))
        #expect(queue.simulatorFootprint == 0)
    }

    @Test func shownKeepsAnIdleOnesLastUseAndTheCap() {
        let queue = Self.queue(nil)
        queue.apply(Self.snapshot(1, Self.sim(.idle, used: 100)))
        #expect(queue.shown.simulators?.first?.lastUsedAt == Date(timeIntervalSince1970: 100))
        #expect(queue.shown.simulatorCap == 4)
    }
}

/// The helper's Show in Session link and the selection it leaves for a window.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorLinkTests {
    private static let session = SessionID(host: HostID(rawValue: "mac"), local: "s1")
    private static let udid = "6F1D2B3A-0000-4000-8000-0000000000B1"

    private static func parse(_ url: URL) -> AppURLRoute {
        AppURLRoute.parse(url, localHost: HostID(rawValue: "mac"), scheme: "percolator-dev")
    }

    @Test func theSimulatorLinkRoundTrips() {
        let url = AppURLRoute.simulatorURL(Self.session, udid: Self.udid, scheme: "percolator-dev")
        #expect(Self.parse(url) == .simulator(Self.session, udid: Self.udid))
    }

    @Test(arguments: ["simulator=nope", "simulator=", "other=1", "simulator=6F1D2B3A-0000-4000-8000-0000000000B1&x=1"])
    func anythingElseAfterTheSessionIsIgnored(query: String) throws {
        let plain = AppURLRoute.sessionURL(Self.session, scheme: "percolator-dev").absoluteString
        #expect(Self.parse(try #require(URL(string: "\(plain)&\(query)"))) == .ignored)
    }

    @Test func theDeviceGoesWithItsSelection() {
        let routes = PendingRoutes()
        let target = HostSession(host: .local, session: Self.session)
        routes.requestSelection(target, simulator: Self.udid)
        #expect(routes.simulator == Self.udid)
        #expect(routes.takeSelection { _ in true } == target)
        #expect(routes.simulator == nil)
        routes.requestSelection(target, simulator: Self.udid)
        routes.requestSelection(target)
        #expect(routes.simulator == nil)
    }
}
