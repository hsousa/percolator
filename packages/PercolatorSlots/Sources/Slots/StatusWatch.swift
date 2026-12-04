import Darwin
import Dispatch
import Foundation
import SlotsClient

/// `xcslot watch --json`'s loop: one `api: 1` line now, then one per change. Vnode sources on the root, `<root>/pools`, each pool
/// directory and its `tickets/` (re-armed as they appear or are replaced) plus a poll (`interval`: a crashed holder
/// changes no directory entry; aging, memory level and priority expiry change holds) trigger a re-read; a status line goes out
/// only when it differs from the last one, and a `screenRun` line after it once per new marker. Sources open BEFORE the first read, so no change after the first line is
/// missed (#615). An unreadable store prints `kind: unavailable` (once per distinct reason) and keeps watching. Every
/// store call and all state below run on `queue`, never the cooperative pool.
public final class StatusWatch: @unchecked Sendable {
    private let store: SlotStore
    private let environment: [String: String]
    private let devices: Bool
    private let pool: String?
    private let queue = DispatchQueue(label: "xcslot.status-watch")
    /// false = stop (the reader went away).
    private let emit: @Sendable (String) -> Bool
    private var sources: [String: any DispatchSourceFileSystemObject] = [:]
    private var timer: (any DispatchSourceTimer)?
    private var stopped = false
    private var pending = false
    private var last: String?
    /// The screen run last printed (the marker's mtime).
    private var screenRun: Date?

    /// - Parameter devices: probe device leases too (`DeviceStore.snapshot` takes free locks for an instant).
    /// - Parameter pool: only that pool's entry (listed empty while it has no directory, like `status`).
    /// - Parameter beforeArming: tests: runs on the queue before the sources open (a slow start).
    public init(
        store: SlotStore, environment: [String: String], interval: Duration = .seconds(2), devices: Bool = false, pool: String? = nil,
        beforeArming: (@Sendable () -> Void)? = nil, emit: @escaping @Sendable (String) -> Bool
    ) {
        self.store = store
        self.environment = environment
        self.devices = devices
        self.pool = pool
        self.emit = emit
        queue.setSpecific(key: Self.queueKey, value: ObjectIdentifier(self))
        queue.async { [self] in
            guard !stopped else { return }
            beforeArming?()
            rearm()
            read()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let tick = DispatchTimeInterval.milliseconds(max(1, Int(interval / .milliseconds(1))))
            timer.schedule(deadline: .now() + tick, repeating: tick)
            timer.setEventHandler { [weak self] in
                guard let self, !stopped else { return }
                rearm()
                read()
            }
            timer.resume()
            self.timer = timer
        }
    }

    /// Stops every source and returns once halted: a line being emitted finishes first, none follows (#1234). From
    /// `emit` (on the queue) it halts in place. Blocks while `emit` runs: never call it from a thread `emit` waits on.
    public func stop() {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self) {
            halt()
        } else {
            queue.sync { halt() }
        }
    }

    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()

    private func halt() {
        stopped = true
        timer?.cancel()
        timer = nil
        for source in sources.values { source.cancel() }
        sources = [:]
    }

    /// Coalesces a burst of vnode events into one read.
    private func changed() {
        rearm()
        guard !pending else { return }
        pending = true
        queue.async { [self] in
            pending = false
            guard !stopped else { return }
            read()
        }
    }

    private func read() {
        let line: String
        do {
            // `xcode` (or the `--pool` pool) is listed even without a directory, like `status`: a fresh store still has a queue.
            var snapshot = store.listing(pool ?? PoolConfig.xcodePool, in: try store.snapshot(environment: environment), environment: environment)
            if let pool { snapshot.pools.removeAll { $0.name != pool } }
            if devices { snapshot.devices = (try? store.devices.snapshot()) ?? [] }
            line = try SlotsAPI.line(StatusDocument.make(snapshot, includeDevices: devices))
        } catch {
            line = (try? SlotsAPI.line(SlotsUnavailable(reason: String(describing: error)))) ?? #"{"api":1,"kind":"unavailable"}"#
        }
        if line != last {
            last = line
            if !emit(line) { return halt() }
        }
        // The reader may have stopped from inside `emit` (halting in place): nothing follows.
        guard !stopped else { return }
        readScreenRun()
    }

    /// After the status line (a client's first line is the queue). The marker is replaced by rename in the root, so the
    /// root's source sees it; a deleted one says nothing.
    private func readScreenRun() {
        let marker = store.root.appending(path: VMImagePlan.screenRunMarker).path
        guard let date = (try? FileManager.default.attributesOfItem(atPath: marker))?[.modificationDate] as? Date,
              date != screenRun, let line = try? SlotsAPI.line(SlotsScreenRun(at: date)) else { return }
        screenRun = date
        if !emit(line) { halt() }
    }

    /// Opens a source for every watched directory that exists and has none yet.
    private func rearm() {
        let pools = store.root.appending(path: "pools", directoryHint: .isDirectory)
        // The root: `config.json` budgets (replaced by rename).
        var paths = [store.root.path, pools.path]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: pools.path)) ?? []
        for name in names where !name.hasPrefix(".") {
            let pool = pools.appending(path: name, directoryHint: .isDirectory)
            paths.append(pool.path)
            paths.append(pool.appending(path: "tickets", directoryHint: .isDirectory).path)
        }
        for path in paths where sources[path] == nil {
            let fd = Darwin.open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source, !stopped else { return }
                if !source.data.isDisjoint(with: [.rename, .delete]) {
                    // The directory went away or moved: watch whatever takes its place.
                    source.cancel()
                    sources[path] = nil
                }
                changed()
            }
            source.setCancelHandler { _ = Darwin.close(fd) }
            source.resume()
            sources[path] = source
        }
    }
}
