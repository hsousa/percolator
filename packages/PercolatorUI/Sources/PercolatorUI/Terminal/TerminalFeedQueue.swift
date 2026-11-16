import Foundation
import PercolatorProtocol
import Synchronization

/// Feeds a renderer's parser off the main thread (#642): `TerminalSession` hands it bytes on main, a serial worker parses
/// them (SwiftTerm's `feed` is safe off main: the parse runs under the terminal lock). Resets and bytes run in the order
/// enqueued; bytes queued behind the running batch merge with the previous op of the same kind (replay or live), so a
/// burst parses as one batch. `room` bounds what may wait: `waitForRoom` suspends the session's loop past it, so a parse
/// slower than the output backs up into the client's stream buffer (bounded, ends in a fresh replay), not into memory here.
final class TerminalFeedQueue: Sendable {
    enum Item: Sendable, Equatable {
        /// RIS through the parser, in order with the bytes around it.
        case reset
        /// `replay`: scrollback history, parsed without answering its queries.
        case bytes(Data, replay: Bool)

        var byteCount: Int {
            if case .bytes(let data, _) = self { data.count } else { 0 }
        }
    }

    /// Queued (not yet parsed) bytes past which `waitForRoom` suspends.
    static let defaultRoom = 1024 * 1024

    private struct State {
        var ops: [Item] = []
        /// Bytes enqueued and not yet parsed (queued + the running batch).
        var bytes = 0
        var running = false
        var roomWaiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
        var idleWaiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
        var nextWaiterID: UInt64 = 0

        subscript(_ kind: WaitKind) -> [UInt64: CheckedContinuation<Void, Never>] {
            get { kind == .room ? roomWaiters : idleWaiters }
            set { if kind == .room { roomWaiters = newValue } else { idleWaiters = newValue } }
        }

        func isDone(_ kind: WaitKind, room: Int) -> Bool {
            kind == .room ? bytes <= room : !running && ops.isEmpty
        }
    }

    private enum WaitKind: Sendable { case room, idle }

    let room: Int
    private let perform: @Sendable (Item) -> Void
    private let worker: DispatchQueue
    private let state = Mutex(State())

    init(room: Int = TerminalFeedQueue.defaultRoom, perform: @escaping @Sendable (Item) -> Void) {
        self.room = room
        self.perform = perform
        worker = DispatchQueue(label: "dev.percolator.terminal-feed", qos: .userInteractive)
    }

    /// Bytes enqueued and not yet parsed.
    var pendingBytes: Int { state.withLock { $0.bytes } }

    func enqueue(_ op: Item) {
        let start: Bool = state.withLock { state in
            state.bytes += op.byteCount
            if case .bytes(let data, let replay) = op, case .bytes(var merged, replay)? = state.ops.last {
                state.ops[state.ops.count - 1] = .reset  // drop the queue's reference so the append doesn't copy
                merged.append(data)
                state.ops[state.ops.count - 1] = .bytes(merged, replay: replay)
            } else {
                state.ops.append(op)
            }
            guard !state.running else { return false }
            state.running = true
            return true
        }
        if start { worker.async { [self] in drain() } }
    }

    /// Returns once no more than `room` bytes wait (at once while there is room; on cancellation too).
    func waitForRoom() async {
        await wait(for: .room)
    }

    /// Returns once everything enqueued so far has been parsed (or on cancellation).
    func drained() async {
        await wait(for: .idle)
    }

    private func drain() {
        while true {
            let batch: [Item] = state.withLock { state in
                defer { state.ops.removeAll() }
                return state.ops
            }
            if batch.isEmpty {
                let idle: [CheckedContinuation<Void, Never>]? = state.withLock { state in
                    // An op enqueued since the batch was taken: keep running (the enqueuer saw `running`).
                    guard state.ops.isEmpty else { return nil }
                    state.running = false
                    defer { state.idleWaiters.removeAll() }
                    return Array(state.idleWaiters.values)
                }
                guard let idle else { continue }
                idle.forEach { $0.resume() }
                return
            }
            for op in batch {
                run(op)
                let ready: [CheckedContinuation<Void, Never>] = state.withLock { state in
                    state.bytes -= op.byteCount
                    guard state.bytes <= room else { return [] }
                    defer { state.roomWaiters.removeAll() }
                    return Array(state.roomWaiters.values)
                }
                ready.forEach { $0.resume() }
            }
        }
    }

    private func run(_ op: Item) {
        guard case .bytes(let data, let replay) = op else {
            perform(op)
            return
        }
        let signpost = Perf.client.beginInterval(Perf.Name.terminalParse, id: Perf.client.makeSignpostID(),
                                                 "\(replay ? "replay" : "live", privacy: .public) \(data.count)")
        perform(op)
        Perf.client.endInterval(Perf.Name.terminalParse, signpost)
    }

    private func wait(for kind: WaitKind) async {
        let id: UInt64 = state.withLock { state in
            state.nextWaiterID += 1
            return state.nextWaiterID
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let now: Bool = state.withLock { state in
                    if state.isDone(kind, room: room) || Task.isCancelled { return true }
                    state[kind][id] = continuation
                    return false
                }
                if now { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0[kind].removeValue(forKey: id) }?.resume()
        }
    }
}
