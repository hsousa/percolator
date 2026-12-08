import Foundation
import PercolatorProtocol

/// The machine-wide build/test queue's stream and requests (#192).
extension DaemonClient {
    /// The one slot-queue subscription (same rules as `DiffSubscription`: pushes held until the answer is known).
    struct SlotSubscription {
        let continuation: AsyncStream<SlotSnapshot>.Continuation
        var revision: UInt64 = 0
        var confirmed = false
        var held: SlotSnapshot?
    }

    /// Follows the machine-wide build/test queue: its current snapshot, then a new one each time it changes. Keeps only the
    /// newest unread snapshot. One stream per client: a new follow replaces (and ends) the previous one. It ends on
    /// `unfollowSlots()` or when the connection closes.
    public func followSlots() async throws -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>) {
        if isClosed { throw ClientError.connectionClosed }
        let (stream, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        slotStream?.continuation.finish()
        slotStream = SlotSubscription(continuation: continuation)
        let response: Response
        do {
            response = try await request(.slotsSubscribe)
        } catch {
            dropSlots(continuation)
            throw error
        }
        switch response {
        case .slotSnapshot(let snapshot):
            guard var current = slotStream, current.continuation == continuation else {
                continuation.finish() // replaced or ended while the response was in flight
                return (snapshot, stream)
            }
            current.revision = snapshot.revision
            current.confirmed = true
            let held = current.held
            current.held = nil
            slotStream = current
            if let held { deliverSlots(held) }
            return (snapshot, stream)
        case .failure(let error):
            dropSlots(continuation)
            throw error
        default:
            dropSlots(continuation)
            throw ClientError.unexpectedResponse
        }
    }

    public func unfollowSlots() async throws {
        slotStream?.continuation.finish()
        slotStream = nil
        try await expectAccepted(.slotsUnsubscribe)
    }

    /// Runs `session`'s waiting jobs next (the daemon's default window when `minutes` is nil).
    public func prioritizeSlot(session: SessionID, minutes: Int?) async throws {
        try await expectAccepted(.slotsPrioritize(SlotPrioritizeParams(sessionID: session, minutes: minutes)))
    }

    /// Signals a queued or running job's `xcslot`.
    public func cancelSlot(job: String) async throws {
        try await expectAccepted(.slotsCancel(SlotCancelParams(jobID: job)))
    }

    /// Shuts a booted simulator down (ADR 0044). The daemon never asks: the caller confirms first.
    public func shutdownSlotSimulator(udid: String) async throws {
        try await expectAccepted(.slotsSimulatorShutdown(SlotSimulatorParams(udid: udid)))
    }

    /// Pins a booted simulator for the person (the daemon's default window when `minutes` is nil).
    public func keepSlotSimulator(udid: String, minutes: Int?) async throws {
        try await expectAccepted(.slotsSimulatorKeep(SlotSimulatorKeepParams(udid: udid, minutes: minutes)))
    }

    /// A booted simulator's last 15 minutes of samples, oldest first (empty for one that isn't booted).
    public func slotSimulatorSamples(udid: String) async throws -> [SlotTimelineSample] {
        switch try await request(.slotsSimulatorSamples(SlotSimulatorParams(udid: udid))) {
        case .slotSimulatorSamples(let samples): return samples
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// A still of a booted simulator's screen; takes no hold of the device.
    public func slotSimulatorScreenshot(udid: String) async throws -> SlotSimulatorScreenshot {
        switch try await request(.slotsSimulatorScreenshot(SlotSimulatorParams(udid: udid))) {
        case .slotSimulatorScreenshot(let screenshot): return screenshot
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    func dropSlots(_ continuation: AsyncStream<SlotSnapshot>.Continuation) {
        continuation.finish()
        if let current = slotStream, current.continuation == continuation { slotStream = nil }
    }

    func deliverSlots(_ snapshot: SlotSnapshot) {
        guard var subscription = slotStream else { return }
        guard subscription.confirmed else {
            if snapshot.revision > (subscription.held?.revision ?? 0) { subscription.held = snapshot }
            slotStream = subscription
            return
        }
        guard snapshot.revision > subscription.revision else { return }
        subscription.revision = snapshot.revision
        slotStream = subscription
        subscription.continuation.yield(snapshot)
    }
}
