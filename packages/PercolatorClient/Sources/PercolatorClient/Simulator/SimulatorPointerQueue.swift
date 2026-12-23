import Foundation
import PercolatorProtocol

/// One simulator view's mouse events to the daemon (`simulator.pointer`, #1544). One batch is in flight at a time;
/// meanwhile only the newest of consecutive moves is kept, and scrolls add up. An event without a pointer (a new
/// connection, an ended one) begins it first.
@MainActor
final class SimulatorPointerQueue {
    /// The daemon's `maxEventsPerBatch`.
    static let maxBatch = 64

    /// A `begin` was submitted and neither its `end` nor a failure followed.
    private(set) var isActive = false
    /// The pointer was lost and the view may not know yet: only its next `begin` brings one back, never a move under way
    /// (which would take it straight back from the tab that took it over).
    private var isLost = false

    private let send: @MainActor ([SimulatorPointerEvent]) async -> Bool
    private let onFailure: @MainActor () -> Void
    private var outbox: [SimulatorPointerEvent] = []
    private var pump: Task<Void, Never>?
    /// Bumps on `reset`: an answer to a batch of an earlier connection changes nothing.
    private var generation = 0

    init(send: @escaping @MainActor ([SimulatorPointerEvent]) async -> Bool, onFailure: @escaping @MainActor () -> Void) {
        self.send = send
        self.onFailure = onFailure
    }

    func submit(_ event: SimulatorPointerEvent) {
        if event.kind == .begin || event.kind == .end { isLost = false }
        switch event.kind {
        case .begin:
            guard !isActive else { return }
            isActive = true
        case .end:
            guard isActive else { return }
            isActive = false
        case .move, .scroll, .buttons:
            guard !isLost else { return }
            if !isActive {
                isActive = true
                outbox.append(.begin)
            }
        }
        if let last = outbox.last, let merged = Self.merged(last, event) {
            outbox[outbox.count - 1] = merged
        } else {
            outbox.append(event)
        }
        startPump()
    }

    /// Two events as one; nil when both must go, and past what the daemon takes in one event.
    private static func merged(_ last: SimulatorPointerEvent, _ next: SimulatorPointerEvent) -> SimulatorPointerEvent? {
        if last.kind == .move, next.kind == .move { return next }
        guard last.kind == .scroll, next.kind == .scroll, last.phase == next.phase, next.phase == nil || next.phase == .changed
        else { return nil }
        let dx = (last.dx ?? 0) + (next.dx ?? 0), dy = (last.dy ?? 0) + (next.dy ?? 0)
        guard max(abs(dx), abs(dy)) <= SimulatorPointerEvent.maxDelta else { return nil }
        return .scroll(dx: dx, dy: dy, phase: next.phase)
    }

    /// A new connection: the old one's hold, and the pointer with it, is gone. The next event begins another.
    func reset() {
        generation += 1
        outbox.removeAll()
        isActive = false
    }

    /// Returns once everything submitted so far was answered.
    func drain() async {
        while let running = pump { await running.value }
    }

    private func startPump() {
        guard pump == nil else { return }
        pump = Task { [weak self] in
            while let self, !outbox.isEmpty {
                let batch = Array(outbox.prefix(Self.maxBatch))
                outbox.removeFirst(batch.count)
                let mine = generation
                let taken = await send(batch)
                if !taken, mine == generation { fail() }
            }
            self?.pump = nil
        }
    }

    /// The daemon ended the pointer with the failed batch: what is queued up to a newer `begin` has nothing to act on.
    private func fail() {
        if let next = outbox.lastIndex(where: { $0.kind == .begin }) {
            outbox.removeFirst(next)
            return
        }
        outbox.removeAll()
        guard isActive else { return }
        isActive = false
        isLost = true
        onFailure()
    }
}
