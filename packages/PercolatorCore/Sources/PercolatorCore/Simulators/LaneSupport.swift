import Foundation
import PercolatorProtocol
import Synchronization

/// Writes one frame on a connection's data path (`FrameTransport.send`).
typealias LaneSend = @Sendable (Frame) async throws -> Void

/// An `any Clock<Duration>` reduced to what the lane needs: time since the lane began, and sleeping.
struct LaneClock: Sendable {
    let elapsed: @Sendable () -> Duration
    let sleep: @Sendable (Duration) async throws -> Void

    init<C: Clock<Duration>>(_ clock: C) {
        let origin = clock.now
        elapsed = { origin.duration(to: clock.now) }
        sleep = { try await clock.sleep(for: $0) }
    }
}

/// How one subscriber's send ended.
enum LaneSendOutcome: Sendable {
    case sent
    /// The transport threw (the connection is going away).
    case failed
    /// Not done within the stall timeout; the send itself may still be pending.
    case stalled
}

enum LaneDelivery {
    /// Sends `frames` in order, racing the whole run against `timeout` on `clock`. Never waits for a send that hangs:
    /// the race resolves `stalled` and the send is left to fail with its connection.
    static func send(_ frames: [Frame], via send: @escaping LaneSend, within timeout: Duration, clock: LaneClock) async -> LaneSendOutcome {
        let once = OnceOutcome()
        let timer = Task {
            try? await clock.sleep(timeout)
            if !Task.isCancelled { once.finish(.stalled) }
        }
        Task {
            do {
                for frame in frames { try await send(frame) }
                once.finish(.sent)
            } catch {
                once.finish(.failed)
            }
        }
        let outcome = await once.wait()
        timer.cancel()
        return outcome
    }

    /// Best effort, off the caller: a `stop` to a peer that may never read it.
    static func stop(_ reason: SimulatorLaneStopReason, streamID: UInt32, via send: @escaping LaneSend) {
        Task { try? await send(SimulatorLaneMessage.stop(reason).frame(streamID: streamID)) }
    }
}

/// The first `finish` wins; `wait` returns it (also when it came first).
private final class OnceOutcome: Sendable {
    private struct State {
        var waiter: CheckedContinuation<LaneSendOutcome, Never>?
        var outcome: LaneSendOutcome?
    }

    private let state = Mutex(State())

    func wait() async -> LaneSendOutcome {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> LaneSendOutcome? in
                if let outcome = state.outcome { return outcome }
                state.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    func finish(_ outcome: LaneSendOutcome) {
        let waiter = state.withLock { state -> CheckedContinuation<LaneSendOutcome, Never>? in
            guard state.outcome == nil else { return nil }
            state.outcome = outcome
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: outcome)
    }
}
