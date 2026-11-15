import Foundation
import PercolatorProtocol

extension DaemonServer {
    /// One `slots.subscribe`: waits for the stream it replaces, subscribes, answers with the snapshot, then pushes every
    /// later one until cancelled or the monitor ends the stream. Only a failed send drops the connection. Cancelled before
    /// it answers, it lets go of the subscription and answers with a failure.
    static func followSlots(
        requestID: UInt64, replacing previous: Task<Void, Never>?, slots: any SlotSubscribing, on connection: any FrameTransport
    ) async {
        await previous?.value
        let superseded = ProtocolError(code: .internalError, message: "This slots subscription was replaced or unsubscribed")
        guard !Task.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let subscription = await slots.subscribe()
        guard !Task.isCancelled else {
            for await _ in subscription.events {}
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        do {
            try await connection.send(fitted(subscription.snapshot) { .response(id: requestID, .slotSnapshot($0)) })
            for await snapshot in subscription.events {
                try await connection.send(fitted(snapshot, as: Envelope.slots))
            }
        } catch {
            if !Task.isCancelled { connection.cancel() }
        }
    }

    /// The frame of the largest count below `limit` that `make` says fits (nil = doesn't fit; `limit` itself is known not
    /// to), by binary search; nil when none does. Shared by `fitted` and `fittedTimeline`.
    static func largestFitting(below limit: Int, _ make: (Int) throws -> Frame?) rethrows -> Frame? {
        var low = 0, high = limit - 1, best: Frame?
        while low <= high {
            let mid = (low + high) / 2
            if let fits = try make(mid) {
                best = fits
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return best
    }

    /// `snapshot` in `envelope` (the subscribe answer or a push) as a frame, cut to fit: the most waiting jobs that fit,
    /// dropped from the end (lowest in the queue first); only if none fit, the most running ones too. Binary search on
    /// the kept count, so a queue just over the limit loses only what it must.
    static func fitted(_ snapshot: SlotSnapshot, as envelope: (SlotSnapshot) -> Envelope) throws -> Frame {
        let whole = try envelope(snapshot).frame()
        guard !FrameCodec.fits(whole) else { return whole }
        let waiting = snapshot.jobs.filter { $0.state == .waiting }.map(\.id)
        let running = snapshot.jobs.filter { $0.state != .waiting }.map(\.id)
        func frame(running keptRunning: Int, waiting keptWaiting: Int) throws -> Frame? {
            let kept = Set(running.prefix(keptRunning)).union(waiting.prefix(keptWaiting))
            var trimmed = snapshot
            trimmed.jobs = snapshot.jobs.filter { kept.contains($0.id) }
            let frame = try envelope(trimmed).frame()
            return FrameCodec.fits(frame) ? frame : nil
        }
        if let best = try largestFitting(below: waiting.count, { try frame(running: running.count, waiting: $0) }) { return best }
        if let best = try largestFitting(below: running.count, { try frame(running: $0, waiting: 0) }) { return best }
        return try envelope(SlotSnapshot(revision: snapshot.revision, pools: snapshot.pools, jobs: [])).frame()
    }
}
