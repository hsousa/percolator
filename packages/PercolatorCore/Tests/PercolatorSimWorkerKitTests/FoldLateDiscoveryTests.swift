import Foundation
import Testing
@testable import PercolatorSimWorkerKit

private let cover = FoldScreen(id: 1, width: 1398, height: 2034, isMain: true)
private let inner = FoldScreen(id: 3, width: 2007, height: 2853, isMain: false)

/// A Duo that is still booting: until `finishBoot()` only the cover has a framebuffer (a look sees one screen), then
/// both do, the inner one lit (#1103).
private final class BootingDuo: FoldScreenProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var booted = false

    func finishBoot() { lock.withLock { booted = true } }
    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func screens() throws -> [FoldScreen] { lock.withLock { booted ? [cover, inner] : [cover] } }
    func brightness(of screen: FoldScreen) throws -> Double { screen.isMain ? 0 : 120 }
    func orientation(of screen: FoldScreen) -> DeviceOrientation? { .portrait }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [WorkerPoseEvent] = []
    func add(_ event: WorkerPoseEvent) { lock.withLock { items.append(event) } }
    var all: [WorkerPoseEvent] { lock.withLock { items } }
}

private struct NoHinge: HingeSending {
    func sweep(udid: String, from: Double, to: Double, ms: Int) async throws {}
    func setOrientation(udid: String, _ orientation: DeviceOrientation) async throws {}
}

private let instant = FoldTiming(poll: .zero, stableChecks: 2, limit: .milliseconds(1), sleep: { _ in })

private struct DiscoveryRig {
    let duo = BootingDuo()
    let events = Events()
    let table: WorkerOpTable

    init() {
        table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withFold(duo, hinge: NoHinge(), timing: instant)
        let events = events
        table.fold.poseSink = { events.add($0) }
    }

    func hello() async -> Set<String> {
        let reply = await table.handle(WorkerRequest(id: 1, op: "hello", udid: "U", args: [:]))
        return Set((reply.result?["capabilities"] ?? "").split(separator: ",").map(String.init))
    }
}

/// A hello answered while the Duo was booting saw one screen: the frame source must keep looking until it sees both
/// (else it captures the unlit display: a black tab) and announce the late discovery (the daemon re-reads `fold`).
@Suite(.timeLimit(.minutes(1))) struct FoldLateDiscoveryTests {
    @Test func aLookAfterBootFindsTheScreensAHelloDuringBootMissed() async {
        let rig = DiscoveryRig()
        #expect(await rig.hello().contains("fold") == false)
        #expect(rig.table.fold.litScreenID() == nil)
        rig.duo.finishBoot()
        await rig.table.fold.followLitScreen(now: .now + FoldState.discoverInterval)
        #expect(rig.table.fold.litScreenID() == inner.id)
        #expect(await rig.hello().contains("fold"))
    }

    @Test func theLateDiscoveryIsAnnouncedOnce() async {
        let rig = DiscoveryRig()
        _ = await rig.hello()
        rig.duo.finishBoot()
        let start = ContinuousClock.now
        await rig.table.fold.followLitScreen(now: start + FoldState.discoverInterval)
        await rig.table.fold.followLitScreen(now: start + FoldState.discoverInterval * 2)
        #expect(rig.events.all == [WorkerPoseEvent(degrees: 0, screen: "inner", angle: 180)])
    }

    @Test func discoveryLooksAreThrottled() async {
        let rig = DiscoveryRig()
        let start = ContinuousClock.now
        await rig.table.fold.followLitScreen(now: start)     // one look: still booting
        rig.duo.finishBoot()
        await rig.table.fold.followLitScreen(now: start + FoldState.discoverInterval - .milliseconds(1))
        #expect(rig.table.fold.litScreenID() == nil)
        await rig.table.fold.followLitScreen(now: start + FoldState.discoverInterval)
        #expect(rig.table.fold.litScreenID() == inner.id)
    }

    @Test func aSingleScreenDeviceKeepsLookingButNeverEmits() async {
        let rig = DiscoveryRig()
        let start = ContinuousClock.now
        await rig.table.fold.followLitScreen(now: start)
        await rig.table.fold.followLitScreen(now: start + FoldState.discoverInterval)
        #expect(rig.table.fold.litScreenID() == nil)
        #expect(rig.events.all.isEmpty)
    }

    @Test func aHelloSeedIsNotAnnounced() async {
        let rig = DiscoveryRig()
        rig.duo.finishBoot()
        #expect(await rig.hello().contains("fold"))
        await rig.table.fold.followLitScreen(now: .now + FoldState.discoverInterval)
        #expect(rig.events.all.isEmpty)
    }
}
