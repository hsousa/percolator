import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// A `PortForwards.Start` recording every listener it starts (and the ports it was asked for).
final class RecordingStart: Sendable {
    let listeners = Locked<[ForwardListener]>([])
    let asked = Locked<[UInt16]>([])

    var startCount: Int { asked.withLock { $0.count } }
    var live: [ForwardListener] { listeners.withLock { $0.filter { !$0.isStopped } } }
    var all: [ForwardListener] { listeners.withLock { $0 } }

    /// Starts a real listener, after `before` (which may throw to fail the start).
    func start(before: @escaping @Sendable (UInt16) async throws -> Void = { _ in }) -> PortForwards.Start {
        { [self] port, binding, source in
            asked.withLock { $0.append(port) }
            try await before(port)
            let listener = try await ForwardListener.start(remotePort: port, binding: binding, source: source)
            listeners.withLock { $0.append(listener) }
            return listener
        }
    }
}

/// #278 review: stopped-lease recovery, retry/backoff without a new snapshot, cancellation, teardown races.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AutoForwardersRetryTests {
    static let session = AutoForwardersTests.session
    static let other = AutoForwardersTests.other

    /// A listener that failed after ready is released and re-leased when the same snapshot comes again (no timer: the
    /// retry delay is far beyond the test).
    @Test func aStoppedLeaseIsReLeasedAtAnIdenticalSnapshot() async {
        let recorder = RecordingStart()
        let (auto, forwards, ports) = makeAutoForwarders(start: recorder.start(), retryDelay: .seconds(3600))
        let hold = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { auto.leasedPorts(of: Self.session) == [3000] })
        #expect(recorder.startCount == 1)
        recorder.all.first?.stop()
        ports.send([3000], to: Self.session)
        #expect(await eventually { recorder.startCount == 2 && recorder.live.count == 1 })
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        await hold.release()
        #expect(recorder.live.isEmpty)
        await forwards.closeAll()
    }

    /// The last hold goes while a start fails: the cancelled task starts no listener for the snapshot's later ports.
    @Test func cancellationMidSnapshotLeasesNoFurtherPorts() async {
        let gate = OpenGate()
        let recorder = RecordingStart()
        let (auto, forwards, ports) = makeAutoForwarders(start: recorder.start { port in
            guard port == 3000 else { return }
            await gate.wait()
            throw PortForwardError.listenerFailed
        })
        defer { gate.open() }
        let hold = auto.hold(session: Self.session)
        ports.send([3000, 3001], to: Self.session)
        #expect(await eventually { await forwards.waitingOnStart == 1 })
        let released = Task { await hold.release() }
        #expect(await eventually { auto.followedSessions.isEmpty })
        gate.open()
        await released.value
        #expect(recorder.asked.withLock { $0 } == [3000])
        #expect(await forwards.activeRemotePorts.isEmpty)
        await forwards.closeAll()
    }

    @Test func aFailingLeaseIsRetriedWithoutANewSnapshot() async {
        let failures = Locked(2)
        let recorder = RecordingStart()
        let (auto, forwards, ports) = makeAutoForwarders(
            start: recorder.start { _ in
                let fail = failures.withLock { left -> Bool in
                    defer { left -= 1 }
                    return left > 0
                }
                if fail { throw PortForwardError.listenerFailed }
            },
            retryDelay: .milliseconds(10))
        let hold = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        #expect(await eventually { auto.leasedPorts(of: Self.session) == [3000] })
        #expect(recorder.startCount == 3)
        await hold.release()
        #expect(await forwards.activeRemotePorts.isEmpty)
        await forwards.closeAll()
    }

    @Test func aStoppedListenerIsReLeasedWithoutANewSnapshot() async {
        let recorder = RecordingStart()
        let (auto, forwards, ports) = makeAutoForwarders(start: recorder.start(), retryDelay: .milliseconds(10))
        let hold = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { auto.leasedPorts(of: Self.session) == [3000] })
        recorder.all.first?.stop()
        #expect(await eventually { recorder.startCount == 2 && recorder.live.count == 1 })
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        await hold.release()
        #expect(recorder.live.isEmpty)
        await forwards.closeAll()
    }

    @Test func retriesStopOnceTheHoldIsReleased() async {
        let recorder = RecordingStart()
        let (auto, forwards, ports) = makeAutoForwarders(
            start: recorder.start { _ in throw PortForwardError.listenerFailed }, retryDelay: .milliseconds(10))
        let hold = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { recorder.startCount >= 3 })
        await hold.release()
        let after = recorder.startCount
        // Negative check: nothing to poll for, so give a leaked retry timer time to fire (well past several backoffs).
        try? await Task.sleep(for: .milliseconds(200))
        #expect(recorder.startCount == after)
        #expect(ports.releases == [Self.session])
        await forwards.closeAll()
    }

    /// Finding 4 (closeAll does not wait for an in-flight drop; harmless): a lease still starting at `closeAll` is
    /// given back once it lands, so nothing stays forwarded or listening.
    @Test func closeAllWhileALeaseIsStartingLeavesNothingRunning() async {
        let gate = OpenGate()
        let recorder = RecordingStart()
        let (auto, forwards, ports) = makeAutoForwarders(start: recorder.start { _ in await gate.wait() })
        defer { gate.open() }
        _ = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { await forwards.waitingOnStart == 1 })
        let closing = Task { await auto.closeAll() }
        #expect(await eventually { auto.isClosed })
        gate.open()
        await closing.value
        #expect(await forwards.activeRemotePorts.isEmpty)
        #expect(recorder.startCount == 1)
        #expect(recorder.live.isEmpty)
        #expect(ports.releases == [Self.session])
        await forwards.closeAll()
    }

    /// A release still tearing down when the same session is held again: one follow stays held, no listener leaks, the
    /// final release gives everything back.
    @Test func releaseThenImmediateReHoldKeepsOneFollow() async {
        let recorder = RecordingStart()
        let (auto, forwards, ports) = makeAutoForwarders(start: recorder.start())
        let first = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        let released = Task { await first.release() }
        #expect(await eventually { auto.followedSessions.isEmpty })
        let second = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        await released.value
        #expect(await eventually { auto.leasedPorts(of: Self.session) == [3000] })
        #expect(await forwards.activeRemotePorts == [3000])
        #expect(ports.follows == [Self.session, Self.session])
        #expect(ports.releases == [Self.session])
        #expect(recorder.live.count == 1)
        await second.release()
        #expect(ports.releases == [Self.session, Self.session])
        #expect(await forwards.activeRemotePorts.isEmpty)
        #expect(recorder.live.isEmpty)
        await forwards.closeAll()
    }
}
