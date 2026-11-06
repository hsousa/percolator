import Foundation
import PercolatorProtocol

/// One simulator view's touch stream to the daemon (`simulator.input`, #290): numbers batches per connection, merges
/// drag moves, gates new gestures, and never leaves a finger down on the device.
@MainActor
final class SimulatorInputQueue {
    /// The daemon's `maxEventsPerBatch`.
    static let maxBatch = 64
    /// Drag moves are merged to the newest per interval.
    static let moveInterval: Duration = .milliseconds(16)

    /// Gate: false drops new gestures (a `down` is refused, so is everything after it until the next accepted `down`)
    /// and pending/new moves; an `up` for a touch whose `down` was sent is always sent, so the device never keeps a
    /// finger down.
    var isEnabled = false {
        didSet { if !isEnabled { dropPendingMove() } }
    }
    /// The last batch number handed to `send` (test seam). The daemon counts per connection from 1.
    private(set) var lastSeq: UInt64 = 0
    /// A `down` was sent and its `up` not yet.
    var hasOpenTouch: Bool { openTouch != nil }

    private let send: @MainActor (_ seq: UInt64, _ events: [SimulatorTouch]) async -> Void
    private let clock: any Clock<Duration>
    /// The open touch's last position that went out (the `up` of `lift` goes there).
    private var openTouch: SimulatorTouch?
    /// The current gesture's `down` was refused: its moves and `up` are ignored.
    private var gestureDropped = false
    private var pendingMove: SimulatorTouch?
    private var flushTask: Task<Void, Never>?
    /// Batches not yet handed to `send`, in arrival order; one pump sends them one at a time.
    private var outbox: [[SimulatorTouch]] = []
    private var pump: Task<Void, Never>?

    init(send: @escaping @MainActor (_ seq: UInt64, _ events: [SimulatorTouch]) async -> Void,
         clock: any Clock<Duration> = ContinuousClock()) {
        self.send = send
        self.clock = clock
    }

    /// `down`/`up` go at once (an `up` first flushes the pending move); moves coalesce: only the newest per interval.
    func submit(_ touch: SimulatorTouch) {
        switch touch.phase {
        case .down:
            guard isEnabled else {
                gestureDropped = true
                return
            }
            gestureDropped = false
            flushPendingMove()
            enqueue([touch])
            openTouch = touch
        case .move:
            guard isEnabled, !gestureDropped, openTouch != nil else { return }
            pendingMove = touch
            armFlush()
        case .up:
            guard openTouch != nil else { return }
            var batch: [SimulatorTouch] = []
            if let pendingMove { batch.append(pendingMove) }
            dropPendingMove()
            batch.append(touch)
            enqueue(batch)
            openTouch = nil
        }
    }

    /// Lifts the open touch (if any) where it last was: the view went away, the session stops.
    func lift() {
        guard var last = openTouch else { return }
        last.phase = .up
        submit(last)
    }

    /// A new connection: seq restarts at 1 (the daemon counts per connection), unsent batches and the pending move are
    /// dropped, the open touch is forgotten (its connection's hold went with it). Never on a re-attach over the same
    /// connection: the daemon would swallow the restarted numbers.
    func reset() {
        lastSeq = 0
        outbox.removeAll()
        dropPendingMove()
        openTouch = nil
        gestureDropped = false
    }

    /// Returns once every batch submitted so far was handed to `send` and answered.
    func drain() async {
        while let running = pump { await running.value }
    }

    private func dropPendingMove() {
        pendingMove = nil
        flushTask?.cancel()
        flushTask = nil
    }

    private func flushPendingMove() {
        guard let move = pendingMove else { return }
        dropPendingMove()
        enqueue([move])
        openTouch = move
    }

    private func armFlush() {
        guard flushTask == nil else { return }
        let clock = clock
        flushTask = Task { [weak self] in
            do { try await clock.sleep(for: Self.moveInterval) } catch { return }
            guard let self, !Task.isCancelled else { return }
            flushTask = nil
            flushPendingMove()
        }
    }

    private func enqueue(_ events: [SimulatorTouch]) {
        var rest = events[...]
        while !rest.isEmpty {
            outbox.append(Array(rest.prefix(Self.maxBatch)))
            rest = rest.dropFirst(Self.maxBatch)
        }
        guard pump == nil else { return }
        pump = Task { [weak self] in
            // Serialised: the next batch waits for the previous answer, so seq order on the wire = arrival order.
            while let self, !outbox.isEmpty {
                let batch = outbox.removeFirst()
                lastSeq += 1
                await send(lastSeq, batch)
            }
            self?.pump = nil
        }
    }
}
