import Foundation
import Testing
@testable import PercolatorSimWorkerKit

/// Real time, short timeouts: `DamageLatch` sleeps on the task clock.
private func waitForWaiter(_ latch: DamageLatch) async throws {
    #expect(await waitFor { latch.hasWaiter })
}

@Suite(.timeLimit(.minutes(1))) struct DamageLatchTests {
    @Test func damageBeforeNextWakesAtOnce() async throws {
        let latch = DamageLatch()
        latch.fire()
        #expect(latch.pendingDamage())
        let clock = ContinuousClock(), begin = clock.now
        // A missed wake would wait out a timeout past the test's time limit.
        #expect(try await latch.next(timeout: TestTiming.beyondTheTimeLimit))
        #expect(clock.now - begin < TestTiming.prompt)
        #expect(!latch.pendingDamage())
    }

    @Test func damageDuringAWaitWakesIt() async throws {
        let latch = DamageLatch()
        let wait = Task { try await latch.next(timeout: .seconds(5)) }
        try await waitForWaiter(latch)
        latch.fire()
        #expect(try await wait.value)
        #expect(!latch.hasWaiter)
        #expect(!latch.pendingDamage())
    }

    @Test func aTimeoutReturnsFalseAndLeavesNothingPending() async throws {
        let latch = DamageLatch()
        #expect(try await !latch.next(timeout: .milliseconds(20)))
        #expect(!latch.hasWaiter)
        #expect(!latch.pendingDamage())
        // Damage after the timeout is kept for the next wait.
        latch.fire()
        #expect(try await latch.next(timeout: .milliseconds(20)))
    }

    @Test func manyFiresWhileNobodyWaitsCoalesceIntoOneWake() async throws {
        let latch = DamageLatch()
        for _ in 0..<10 { latch.fire() }
        #expect(try await latch.next(timeout: .seconds(5)))
        #expect(try await !latch.next(timeout: .milliseconds(20)))
        // Every raw event is still counted (the guest's redraw rate).
        #expect(latch.eventCount == 10)
    }

    /// M1: damage after the hand-off to a waiter (before that waiter ran again) must wake the NEXT wait.
    @Test func damageAfterTheHandOffIsNotLost() async throws {
        for _ in 0..<50 {
            let latch = DamageLatch()
            let wait = Task { try await latch.next(timeout: .seconds(5)) }
            try await waitForWaiter(latch)
            latch.fire()
            latch.fire()
            #expect(try await wait.value)
            #expect(latch.pendingDamage())
            #expect(try await latch.next(timeout: .milliseconds(200)))
        }
    }

    @Test func cancellationThrowsAndClearsTheWaiter() async throws {
        let latch = DamageLatch()
        let wait = Task { try await latch.next(timeout: .seconds(30)) }
        try await waitForWaiter(latch)
        wait.cancel()
        await #expect(throws: CancellationError.self) { try await wait.value }
        #expect(!latch.hasWaiter)
        // Damage after the cancelled wait is kept, not handed to the dead waiter.
        latch.fire()
        #expect(latch.pendingDamage())
        #expect(try await latch.next(timeout: .milliseconds(200)))
    }

    @Test func aCancelledTaskThrowsBeforeWaiting() async {
        let latch = DamageLatch()
        latch.fire()
        let wait = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await latch.next(timeout: .seconds(5))
        }
        await #expect(throws: CancellationError.self) { try await wait.value }
        #expect(latch.pendingDamage())
    }

    /// Damage racing the timeout is either the wait's wake or left pending: exactly one, never lost, never twice.
    @Test func damageRacingTheTimeoutIsNeverLost() async throws {
        let latch = DamageLatch()
        for round in 0..<200 {
            let wait = Task { try await latch.next(timeout: .microseconds(500)) }
            let fire = Task.detached {
                do { try await Task.sleep(for: .microseconds(Int64(round % 10) * 100)) } catch { return }
                latch.fire()
            }
            let woken = try await wait.value
            await fire.value
            #expect(woken != latch.pendingDamage(), "round \(round)")
            if latch.pendingDamage() { #expect(try await latch.next(timeout: .milliseconds(200))) }
        }
    }
}

private final class ObserverCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func bump() { lock.withLock { value += 1 } }
}

@Suite(.timeLimit(.minutes(1))) struct LitScreenObserverTests {
    private let cover = FoldScreen(id: 1, width: 4, height: 8, isMain: true)
    private let inner = FoldScreen(id: 3, width: 8, height: 8, isMain: false)

    @Test func foldStateReportsALitScreenChangeOnly() {
        let state = FoldState()
        let seen = ObserverCount()
        let token = state.addLitScreenObserver { seen.bump() }
        #expect(token != nil)
        state.update { $0.screens = [cover, inner]; $0.lit = cover }
        #expect(seen.count == 1)
        // Same lit screen: no change.
        state.update { $0.orientation = .landscapeRight; $0.lit = cover }
        #expect(seen.count == 1)
        state.update { $0.lit = inner }
        #expect(seen.count == 2)
        if let token { state.removeLitScreenObserver(token) }
        state.update { $0.lit = cover }
        #expect(seen.count == 2)
    }

    /// I3: the lit screen changing (a fold) wakes the damage-driven pump at once, not at the next heartbeat.
    @Test func aLitScreenChangeFiresTheFrameSourceDamage() {
        let state = FoldState()
        let source = IOSurfaceFrameSource(udid: "7E1A2B3C-0000-4000-8000-000000000002", developerDir: "/Dev", chooser: state)
        source.enableDamage()
        #expect(!source.latch.pendingDamage())
        state.update { $0.screens = [cover, inner]; $0.lit = inner }
        #expect(source.latch.pendingDamage())
        source.stopDamage()
    }

    @Test func aStoppedFrameSourceStopsObserving() async throws {
        let state = FoldState()
        let source = IOSurfaceFrameSource(udid: "7E1A2B3C-0000-4000-8000-000000000002", developerDir: "/Dev", chooser: state)
        source.enableDamage()
        source.stopDamage()
        state.update { $0.screens = [cover, inner]; $0.lit = inner }
        #expect(!source.latch.pendingDamage())
        #expect(state.observerCount == 0)
    }

    @Test func aReleasedFrameSourceStopsObserving() {
        let state = FoldState()
        var source: IOSurfaceFrameSource? = IOSurfaceFrameSource(
            udid: "7E1A2B3C-0000-4000-8000-000000000002", developerDir: "/Dev", chooser: state
        )
        source?.enableDamage()
        #expect(state.observerCount == 1)
        source = nil
        #expect(state.observerCount == 0)
    }

    /// The `frame` op's source (never enabled) neither observes the lit screen nor registers damage.
    @Test func aSourceWithoutEnableDamageNeverRegisters() {
        let state = FoldState()
        let source = IOSurfaceFrameSource(udid: "7E1A2B3C-0000-4000-8000-000000000002", developerDir: "/Dev", chooser: state)
        #expect(state.observerCount == 0)
        #expect(!source.wantsDamageRegistration)
        source.enableDamage()
        source.enableDamage()
        #expect(state.observerCount == 1)
        #expect(source.wantsDamageRegistration)
        source.stopDamage()
        #expect(!source.wantsDamageRegistration)
        // Enabling after the stop does nothing.
        source.enableDamage()
        #expect(!source.wantsDamageRegistration)
        #expect(state.observerCount == 0)
    }

    @Test func damageStateRegistersOnlyOnceEnabledAndNotStopped() {
        let state = DamageState()
        #expect(!state.shouldRegister)
        #expect(state.enable())
        #expect(!state.enable())
        #expect(state.shouldRegister)
        #expect(state.stop())
        #expect(!state.shouldRegister)
        #expect(!state.enable())
    }
}

/// Records whether anything enabled its damage (the `frame` op must not).
private final class EnableRecordingSource: FrameSource, FrameSourceProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var enables = 0
    var enableCount: Int { lock.withLock { enables } }
    func enableDamage() { lock.withLock { enables += 1 } }
    func nextFrame(timeout: Duration) async throws -> Frame {
        Frame(width: 1, height: 1, bytesPerRow: 4, pixels: Data(count: 4))
    }
    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func makeSource(udid: String, developerDir: String) async throws -> any FrameSource { self }
}

@Suite(.timeLimit(.minutes(1))) struct FrameOpDamageTests {
    @Test func theFrameOpNeverEnablesDamage() async {
        let source = EnableRecordingSource()
        let ops = WorkerOpTable(developerDir: "/Dev", loader: { nil }).withFramebuffer(source)
        for id in 1...3 {
            let reply = await ops.handle(WorkerRequest(id: id, op: "frame", udid: "7E1A2B3C-0000-4000-8000-000000000002"))
            #expect(reply.ok)
        }
        #expect(source.enableCount == 0)
    }
}
