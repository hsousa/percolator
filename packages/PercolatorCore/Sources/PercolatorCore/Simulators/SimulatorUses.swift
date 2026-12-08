import Foundation
import os
import Synchronization

/// This daemon's side of `SimUseStore` (#1029): one shared lock per device it holds, is attaching or shows in a tab.
/// Every call is applied in order on one queue (the files block); a lock that couldn't be taken is retried by the next
/// change, `use(root:)` or `refresh`.
final class SimulatorUses: Sendable {
    enum Source: Sendable { case holds, tabs }

    private struct State {
        var store: SimUseStore?
        var wanted: [Source: Set<String>] = [:]
        var held: [String: SimUseLock] = [:]
        /// This daemon's own claims, while their taker keeps them.
        var claims: [String: WeakLock] = [:]
        /// Devices whose own lock is let go for a claim of this daemon's (`claim(udid:droppingOwnUse:)`) until `endClaim`.
        var suspended: Set<String> = []
        var closed = false
        var logged: Set<String> = []
    }

    private struct WeakLock {
        weak var lock: SimUseLock?
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "percolator.simulators.uses")

    /// xcslot's store root; nothing is locked before it is known.
    func use(root: URL) {
        change { state in
            guard state.store?.root != root else { return }
            state.held = [:]
            state.store = SimUseStore(root: root)
        }
    }

    /// Replaces what `source` uses, in any letter case.
    func set(_ udids: Set<String>, from source: Source) {
        let udids = Set(udids.map { $0.uppercased() })
        change { $0.wanted[source] = udids }
    }

    func refresh() { change { _ in } }

    /// Whether any daemon, this one included, holds a lock on `udid`; unknown counts as used.
    func isUsed(udid: String) async -> Bool {
        await onQueue { $0.store?.isUsed(udid: udid) != false }
    }

    /// Whether another daemon holds a lock on `udid`. While this one holds or claims it that can't be told (flocks don't
    /// say whose they are) and reads false; unknown otherwise counts as used.
    func isUsedByAnother(udid: String) async -> Bool {
        await onQueue { state in
            guard state.held[udid.uppercased()] == nil, state.claims[udid.uppercased()]?.lock?.isHeld != true,
                  let store = state.store else { return false }
            return store.isUsed(udid: udid) != false
        }
    }

    /// `udid` to this caller alone (to shut it down); nil while any daemon uses it or when that can't be told.
    /// `droppingOwnUse` (eviction, ADR 0044: a tab doesn't protect a device): this daemon's own lock for a tab showing it
    /// is let go first, so only another daemon's use refuses; nil while this daemon holds it (`.holds`). Each such call
    /// is followed by `endClaim(udid:)`, which takes the tab's lock again.
    func claim(udid: String, droppingOwnUse: Bool = false) async -> SimUseLock? {
        await onQueue { state in
            let key = udid.uppercased()
            if droppingOwnUse {
                guard state.wanted[.holds]?.contains(key) != true else { return nil }
                state.suspended.insert(key)
                // A dropped lock releases itself.
                state.held[key] = nil
            }
            do {
                let lock = try state.store?.claim(udid: udid)
                if let lock { state.claims[key] = WeakLock(lock: lock) }
                return lock
            } catch {
                Self.log("could not claim simulator \(udid): \(error)", once: &state.logged)
                return nil
            }
        }
    }

    /// A claim of `udid` is over (released or never taken): its own locks are taken again, with any other refused one.
    func endClaim(udid: String) {
        let key = udid.uppercased()
        change { $0.suspended.remove(key) }
    }

    /// Returns once every earlier change is applied (tests).
    func settled() async { await onQueue { _ in } }

    /// Releases every lock for good (daemon stop).
    func close() async {
        await onQueue { state in
            state.closed = true
            state.held = [:]
        }
    }

    private func change(_ apply: @escaping @Sendable (inout State) -> Void) {
        queue.async {
            self.state.withLock { state in
                apply(&state)
                Self.reconcile(&state)
            }
        }
    }

    private func onQueue<T: Sendable>(_ body: @escaping @Sendable (inout State) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.state.withLock { body(&$0) }) }
        }
    }

    private static func reconcile(_ state: inout State) {
        guard let store = state.store, !state.closed else { return }
        let wanted = state.wanted.values.reduce(into: Set<String>()) { $0.formUnion($1) }.subtracting(state.suspended)
        // A dropped lock releases itself.
        state.held = state.held.filter { wanted.contains($0.key) }
        for udid in wanted where state.held[udid] == nil {
            do { state.held[udid] = try store.share(udid: udid) } catch {
                log("could not publish the use of simulator \(udid): \(error)", once: &state.logged)
            }
        }
    }

    private static func log(_ message: String, once logged: inout Set<String>) {
        guard logged.insert(message).inserted else { return }
        logger.error("\(message, privacy: .public)")
    }
}
