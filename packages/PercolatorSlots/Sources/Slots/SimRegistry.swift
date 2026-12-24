import Foundation
import Synchronization

/// `<root>/sims.json`: simulators created for a worktree, deleted when it goes away. Mutations run under
/// `<root>/.sims.lock`; writes are atomic. A corrupt file reads as empty (bad entries are dropped, good ones kept) and
/// the next mutation rewrites it.
public struct SimRegistry: Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public var udid: String
        public var worktree: String
        public var registeredAt: Date
        /// The simulator's name; nil from `sim register` and older writers (#1016).
        public var name: String?
        /// When it was last registered or used for a run; nil from older writers (#1016).
        public var lastUsed: Date?
        /// True after a run on it failed with its runtime not installed (#1030): `xcslot` asks `simctl` again instead of
        /// taking it on sight. A later use or registration clears it.
        public var runtimeMissing: Bool?
        /// The runtime identifier it was created or last used on (#1065: one private sim per name and runtime); nil from
        /// older writers until a use records the one `simctl` lists it under.
        public var runtime: String?
        /// The resolved off ids of its services (`SlotsSimServices`, ADR 0045), set by `sim services`; nil = the built-in
        /// defaults. Only a private simulator is slimmed.
        public var servicesOff: [String]?
        /// Table labels `sim services` turned on in the booted device with `launchctl enable` (#1363): launchd wrote `false`
        /// for them into its `disabled.plist`, an entry ours to undo. Cleared by the next write while shut down.
        public var servicesLive: [String]?

        public init(udid: String, worktree: String, registeredAt: Date, name: String? = nil, lastUsed: Date? = nil) {
            self.udid = udid
            self.worktree = worktree
            self.registeredAt = registeredAt
            self.name = name
            self.lastUsed = lastUsed
        }
    }

    public let root: URL

    public init(root: URL) { self.root = root }

    var file: URL { root.appending(path: "sims.json") }
    var lockPath: String { root.appending(path: ".sims.lock").path }

    /// Adds `udid`, replacing an existing entry for it (whose name and runtime stay when nil). One new to
    /// `worktree` takes that checkout's off-list (#1517), so its first boot there has it; else it keeps its own.
    public func register(udid: String, worktree: String, name: String? = nil, runtime: String? = nil, now: Date = Date()) throws {
        try mutate { entries in
            let existing = entries.first { $0.udid == udid }
            entries.removeAll { $0.udid == udid }
            var entry = Entry(udid: udid, worktree: worktree, registeredAt: now, name: name ?? existing?.name, lastUsed: now)
            entry.runtime = runtime ?? existing?.runtime
            entry.servicesOff = existing?.worktree == worktree ? existing?.servicesOff : checkoutServices()[worktree]
            entry.servicesLive = existing?.servicesLive
            entries.append(entry)
        }
    }

    /// Adds the `incoming` entries whose udid isn't registered, as they are (the daemon's one-time import from the shared
    /// store, ADR 0030). Returns how many were added.
    @discardableResult
    public func importing(_ incoming: [Entry]) throws -> Int {
        var added = 0
        try mutate { entries in
            for entry in incoming where !entries.contains(where: { $0.udid == entry.udid }) {
                entries.append(entry)
                added += 1
            }
        }
        return added
    }

    /// Records a use of `udid` under `name` (and `runtime` when given). An unregistered one stays unregistered.
    public func touch(udid: String, name: String, runtime: String? = nil, now: Date = Date()) throws {
        try mutate { entries in
            guard let index = entries.firstIndex(where: { $0.udid == udid }) else { return }
            entries[index].name = name
            entries[index].lastUsed = now
            entries[index].runtimeMissing = nil
            if let runtime { entries[index].runtime = runtime }
        }
    }

    /// Sets the off-list of a registered `udid` (nil = the built-in defaults). False when it isn't registered.
    @discardableResult
    public func setServices(udid: String, off: [String]?) throws -> Bool {
        var found = false
        try mutate { entries in
            guard let index = entries.firstIndex(where: { $0.udid == udid }) else { return }
            entries[index].servicesOff = off
            found = true
        }
        return found
    }

    /// Adds `labels` to `udid`'s `servicesLive`; `nil` clears it. False when it isn't registered.
    @discardableResult
    public func setServicesLive(udid: String, adding labels: [String]?) throws -> Bool {
        var found = false
        try mutate { entries in
            guard let index = entries.firstIndex(where: { $0.udid == udid }) else { return }
            if let labels {
                let live = Set(entries[index].servicesLive ?? []).union(labels)
                entries[index].servicesLive = live.isEmpty ? nil : live.sorted()
            } else {
                entries[index].servicesLive = nil
            }
            found = true
        }
        return found
    }

    /// The runtimes whose launchd jobs were checked against the service table (`SimServices.drift`), by runtime
    /// identifier: the table labels each lacks. `<root>/sim-services.json`, written under `.sims.lock`.
    public func serviceDrift() -> [String: [String]] {
        guard let data = StoreFiles.read(driftFile, limit: StoreFiles.maxSimsBytes),
              let drift = try? StoreCoding.decoder().decode(ServiceDrift.self, from: data) else { return [:] }
        return drift.runtimes
    }

    /// Records `missing` for `runtime`; false when another writer recorded it first (it is logged once).
    @discardableResult
    public func recordServiceDrift(runtime: String, missing: [String]) throws -> Bool {
        var recorded = false
        try StoreFiles.createDirectory(root)
        try FileLock.withLock(at: lockPath) {
            try StoreFiles.sweepTemps(in: root)
            var drift = ServiceDrift(runtimes: serviceDrift())
            guard drift.runtimes[runtime] == nil else { return }
            drift.runtimes[runtime] = missing
            try StoreFiles.writeAtomically(try StoreCoding.encoder().encode(drift), to: driftFile)
            recorded = true
        }
        return recorded
    }

    var driftFile: URL { root.appending(path: "sim-services.json") }

    private struct ServiceDrift: Codable {
        var runtimes: [String: [String]]

        init(runtimes: [String: [String]]) { self.runtimes = runtimes }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            runtimes = (try? c.decodeIfPresent([String: [String]].self, forKey: .runtimes)) ?? [:]
        }
    }

    /// Sets `runtimeMissing` on the registered `udids`. Runs after a run, so it gives up (throws) after `wait` seconds on a
    /// held registry lock.
    public func markRuntimeMissing(udids: Set<String>, waitingAtMost wait: TimeInterval = 2) throws {
        guard !udids.isEmpty else { return }
        try mutate(waitingAtMost: wait) { entries in
            for index in entries.indices where udids.contains(entries[index].udid) { entries[index].runtimeMissing = true }
        }
    }

    public func entries() throws -> [Entry] { read() }

    /// Whether `prune` may treat `worktree` as removed: it is not a directory, and it isn't on a volume that is merely
    /// unmounted (`/Volumes/<name>` absent: the worktree may come back with the disk). Empty path = gone.
    public static func worktreeIsGone(_ worktree: String, isDirectory: (String) -> Bool) -> Bool {
        guard !worktree.isEmpty else { return true }
        if isDirectory(worktree) { return false }
        let components = URL(fileURLWithPath: worktree).standardizedFileURL.pathComponents
        if components.count > 3, components[0] == "/", components[1] == "Volumes", !isDirectory("/Volumes/\(components[2])") {
            return false
        }
        return true
    }

    /// `worktreeIsGone`'s probe for deleting: a directory, or `stat` failing other than ENOENT/ENOTDIR (no permission, a
    /// TCC-protected folder): unknown is never gone.
    public static func mayBeDirectory(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var info = stat()
        guard stat(path, &info) == 0 else { return errno != ENOENT && errno != ENOTDIR }
        return info.st_mode & S_IFMT == S_IFDIR
    }

    /// Another holder kept the ensure lock past the timeout (a hung `simctl` must not block every later run).
    public struct EnsureLockTimeout: Error, Sendable {}

    /// Runs `body` holding `<root>/<SimEnsure.lockName(for: name)>` (never unlinked): two `sim ensure` runs for one
    /// name never both create. Separate from `.sims.lock`, which `register` takes inside `body`. Polls a non-blocking
    /// flock every `poll` (`onWait` once, before the first sleep); after sleeping `timeout` in total throws
    /// `EnsureLockTimeout`. Other lock I/O failures throw their `SlotError`.
    public func withEnsureLock<T>(
        name: String, timeout: Duration, poll: Duration = .milliseconds(200), onWait: () -> Void,
        sleep: (Duration) -> Void = { Thread.sleep(forTimeInterval: Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18) },
        _ body: () throws -> T
    ) throws -> T {
        let fd = try openEnsureLock(name: name)
        defer { FileLock.unlockAndClose(fd) }
        var waited = Duration.zero
        while try !FileLock.tryLock(fd) {
            guard waited < timeout else { throw EnsureLockTimeout() }
            if waited == .zero { onWait() }
            sleep(poll)
            waited += poll
        }
        return try body()
    }

    /// A held ensure lock; released by `release()` or when dropped.
    public final class EnsureLock: Sendable {
        private let descriptor: Mutex<Int32?>

        init(_ descriptor: Int32) { self.descriptor = Mutex(descriptor) }

        deinit { release() }

        public func release() {
            descriptor.withLock { held in
                if let descriptor = held { FileLock.unlockAndClose(descriptor) }
                held = nil
            }
        }
    }

    /// The ensure lock of `name` without waiting (for an async caller that polls); nil while another holder has it.
    public func tryEnsureLock(name: String) throws -> EnsureLock? {
        let fd = try openEnsureLock(name: name)
        let lock = EnsureLock(fd)
        return try FileLock.tryLock(fd) ? lock : nil
    }

    private func openEnsureLock(name: String) throws -> Int32 {
        try StoreFiles.createDirectory(root)
        return try FileLock.open(root.appending(path: SimEnsure.lockName(for: name)).path, flags: O_RDWR | O_CREAT)
    }

    public func remove(udids: Set<String>) throws {
        guard !udids.isEmpty else { return }
        try mutate { $0.removeAll { udids.contains($0.udid) } }
    }

    /// Entries whose worktree is `worktree` or inside it (path-component prefix).
    public func entries(inside worktree: String) throws -> [Entry] {
        read().filter { Ticket.path($0.worktree, isInside: worktree) }
    }

    private func mutate(waitingAtMost wait: TimeInterval? = nil, _ change: (inout [Entry]) -> Void) throws {
        try StoreFiles.createDirectory(root)
        let rewrite = {
            // Root temp files are written only under this lock (sims.json); unlocked leftovers are a crashed writer's.
            try StoreFiles.sweepTemps(in: root)
            var entries = read()
            change(&entries)
            try StoreFiles.writeAtomically(try StoreCoding.encoder().encode(entries), to: file)
        }
        if let wait {
            try FileLock.withLock(at: lockPath, waitingAtMost: wait, rewrite)
        } else {
            try FileLock.withLock(at: lockPath, rewrite)
        }
    }

    private func read() -> [Entry] {
        guard let data = StoreFiles.read(file, limit: StoreFiles.maxSimsBytes),
              let lossy = try? StoreCoding.decoder().decode([Lossy].self, from: data) else { return [] }
        return lossy.compactMap(\.entry)
    }

    /// One array element; nil when it is not a valid entry.
    private struct Lossy: Decodable {
        let entry: Entry?
        init(from decoder: any Decoder) throws { entry = try? Entry(from: decoder) }
    }
}
