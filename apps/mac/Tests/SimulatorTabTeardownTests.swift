import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

private enum TeardownFixture {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let udid = "A"
    static let key = SimulatorKey(session: session, udid: udid)
    static let booted = SimulatorState(
        sessionID: session,
        devices: [SimulatorDevice(udid: udid, name: "iPhone", runtime: "iOS 27", state: .booted, isAvailable: true)],
        attached: [SimulatorDeviceState(udid: udid, status: .running, capabilities: ["hid"])])
}

/// A connection that accepts the simulator stream (its first state: `TeardownFixture.booted`), answers
/// `simulator.attach` with a ring and records every request; once `close()`d every request fails.
private final class RecordingSimulatorSource: SimulatorSource, Sendable {
    private struct State {
        var requests: [Request] = []
        var unfollows = 0
        var closed = false
        var streams: [AsyncStream<SimulatorState>.Continuation] = []
    }

    private let state = Mutex(State())

    var attaches: Int { state.withLock { $0.requests.filter { if case .simulatorAttach = $0 { true } else { false } }.count } }
    var detaches: Int { state.withLock { $0.requests.filter { if case .simulatorDetach = $0 { true } else { false } }.count } }
    var unfollows: Int { state.withLock { $0.unfollows } }
    var isClosed: Bool { state.withLock { $0.closed } }

    /// Later requests fail; `finishingStreams: false` = the link is gone but its state stream hasn't ended yet (the
    /// session still sends its detach there).
    func close(finishingStreams: Bool = true) {
        let streams = state.withLock { current in
            current.closed = true
            return current.streams
        }
        if finishingStreams { for stream in streams { stream.finish() } }
    }

    func follow(simulators session: SessionID) async throws -> SimulatorStateFollow {
        let (stream, continuation) = AsyncStream.makeStream(of: SimulatorState.self, bufferingPolicy: .bufferingNewest(1))
        try state.withLock { current in
            if current.closed { throw ClientError.connectionClosed }
            current.streams.append(continuation)
        }
        continuation.yield(TeardownFixture.booted)
        return SimulatorStateFollow(id: UUID(), states: stream)
    }

    func unfollow(simulators session: SessionID, id: UUID) async { state.withLock { $0.unfollows += 1 } }

    func request(_ request: Request) async throws -> Response {
        try state.withLock { current in
            current.requests.append(request)
            if current.closed { throw ClientError.connectionClosed }
        }
        guard case .simulatorAttach(let params) = request else { return .accepted }
        return .simulatorAttached(SimulatorAttached(
            udid: params.udid, streamID: 1, width: 100, height: 200, orientationDegrees: 0, ringName: "ring"))
    }

    func openSimulatorLane(
        streamID: UInt32, sink: any SimulatorFrameSink, maxLongSide: UInt16, codecPrefs: [SimulatorCodec],
        clock: @escaping @Sendable () -> UInt64, restartOnDecodeFailure: Bool
    ) async -> SimulatorLane {
        SimulatorLane(streamID: streamID, sink: sink, maxLongSide: maxLongSide, codecPrefs: codecPrefs, clock: clock,
                      send: { _ in }, restartOnDecodeFailure: restartOnDecodeFailure)
    }

    func closeSimulatorLane(_ lane: SimulatorLane) async {}
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorTabTeardownTests {
    typealias F = HostScopeFixtures

    private static let hooks = SimulatorTabController.Hooks(
        setDevice: { _ in }, coreAgent: { nil }, attach: { _, _ in nil }, report: { _ in })

    private static func registry(_ source: RecordingSimulatorSource) -> SimulatorSessionRegistry {
        SimulatorSessionRegistry { SimulatorSession(key: $0, source: { source }) }
    }

    private static func controller(_ source: RecordingSimulatorSource, registry: SimulatorSessionRegistry) -> SimulatorTabController {
        SimulatorTabController(sessionID: TeardownFixture.session, isLocal: true, registry: registry, source: { source }, hooks: hooks,
                               screenshots: SimulatorScreenshotActions())
    }

    /// Attached and booted with the ring shown: a ring callback would re-attach while the stream runs.
    private static func attached(_ source: RecordingSimulatorSource, _ tab: SimulatorTabController) async -> Bool {
        tab.show(udid: TeardownFixture.udid)
        return await F.eventually {
            tab.lease?.session.device?.state == .booted && tab.lease?.session.attachment != nil && tab.stream?.mode != .waiting
        }
    }

    @Test func hidingStopsTheStreamAndDetachesTheDevice() async {
        let source = RecordingSimulatorSource()
        let registry = Self.registry(source)
        let tab = Self.controller(source, registry: registry)
        #expect(await Self.attached(source, tab))
        let stream = tab.stream
        tab.hide()
        #expect(registry.existing(TeardownFixture.key) == nil)
        #expect(await F.eventually { source.detaches == 1 && source.unfollows == 1 })
        #expect(await F.eventually { stream?.mode == .waiting })
    }

    @Test func aRingCallbackAfterHidingSendsNoAttach() async {
        let source = RecordingSimulatorSource()
        let tab = Self.controller(source, registry: Self.registry(source))
        #expect(await Self.attached(source, tab))
        let stream = tab.stream
        let before = source.attaches
        tab.hide()
        // What the ring view reports when its ring is replaced or goes, landing after the view went.
        stream?.ringReplaced()
        stream?.ringLost()
        #expect(await F.eventually { source.detaches == 1 && source.unfollows == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.attaches == before)
    }

    @Test func hidingDismissesTheToast() {
        let source = RecordingSimulatorSource()
        let tab = Self.controller(source, registry: Self.registry(source))
        tab.show(udid: TeardownFixture.udid)
        tab.toast.show(png: Data([1]))
        tab.hide()
        #expect(tab.toast.toast == nil)
    }

    @Test func aLeaseFromAGoneConnectionStillReleasesIntoItsOwnRegistry() async {
        let source = RecordingSimulatorSource()
        let registry = Self.registry(source)
        let tab = Self.controller(source, registry: registry)
        #expect(await Self.attached(source, tab))
        // The host goes (its connection closes) while the tab still holds the device.
        source.close(finishingStreams: false)
        let before = source.attaches
        tab.hide()
        #expect(registry.existing(TeardownFixture.key) == nil)
        // The best-effort detach goes to the closed connection and fails quietly.
        #expect(await F.eventually { source.detaches == 1 && source.unfollows == 1 })
        #expect(tab.heldKey == nil)
        #expect(source.attaches == before)
    }

    @Test func aConnectionThatEndedNeedsNoDetach() async {
        let source = RecordingSimulatorSource()
        // Like `DaemonStore.client`: an ended connection is no longer offered (nil until the next link). A connection
        // still offered whose state stream merely ended gets the detach (its hold may live on the daemon).
        let offered: @MainActor () -> (any SimulatorSource)? = { source.isClosed ? nil : source }
        let registry = SimulatorSessionRegistry { SimulatorSession(key: $0, source: offered) }
        let tab = SimulatorTabController(sessionID: TeardownFixture.session, isLocal: true, registry: registry,
                                         source: offered, hooks: Self.hooks, screenshots: SimulatorScreenshotActions())
        #expect(await Self.attached(source, tab))
        // The stream ended with the connection: the daemon dropped its holds, the session is reconnecting.
        source.close()
        #expect(await F.eventually { tab.lease?.session.phase == .reconnecting })
        tab.hide()
        #expect(registry.existing(TeardownFixture.key) == nil)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.detaches == 0)
        #expect(tab.heldKey == nil)
    }

    @Test func aRemovedRemotesScopeTakesBackItsSimulatorLeases() async throws {
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let scope = HostScope(connection: remote, isUITesting: false, viewing: { [] })
        let tab = SimulatorTabController(
            sessionID: TeardownFixture.session, isLocal: false, registry: scope.simulatorSessions,
            source: { [store = scope.store] in store.client }, hooks: Self.hooks,
            screenshots: SimulatorScreenshotActions())
        tab.show(udid: TeardownFixture.udid)
        #expect(scope.simulatorSessions.existing(TeardownFixture.key) != nil)
        try await hosts.removeHost(remote.remote!.id)
        scope.stop()
        // The view goes after its host: the hold returns to the scope it came from.
        tab.hide()
        #expect(scope.simulatorSessions.existing(TeardownFixture.key) == nil)
        await hosts.stopAll()
    }
}
