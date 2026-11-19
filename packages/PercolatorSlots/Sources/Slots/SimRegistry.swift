import Foundation

/// `<root>/sims.json`: simulators created for a worktree, deleted when it goes away. Mutations run under
/// `<root>/.sims.lock`; writes are atomic. A corrupt file reads as empty (bad entries are dropped, good ones kept) and
/// the next mutation rewrites it.
public struct SimRegistry: Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public var udid: String
        public var worktree: String
        public var registeredAt: Date

        public init(udid: String, worktree: String, registeredAt: Date) {
            self.udid = udid
            self.worktree = worktree
            self.registeredAt = registeredAt
        }
    }

    public let root: URL

    public init(root: URL) { self.root = root }

    var file: URL { root.appending(path: "sims.json") }
    var lockPath: String { root.appending(path: ".sims.lock").path }

    /// Adds `udid`, replacing an existing entry for it.
    public func register(udid: String, worktree: String) throws {
        try mutate { entries in
            entries.removeAll { $0.udid == udid }
            entries.append(Entry(udid: udid, worktree: worktree, registeredAt: Date()))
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
        try StoreFiles.createDirectory(root)
        let fd = try FileLock.open(root.appending(path: SimEnsure.lockName(for: name)).path, flags: O_RDWR | O_CREAT)
        defer { FileLock.close(fd) }
        var waited = Duration.zero
        while try !FileLock.tryLock(fd) {
            guard waited < timeout else { throw EnsureLockTimeout() }
            if waited == .zero { onWait() }
            sleep(poll)
            waited += poll
        }
        return try body()
    }

    public func remove(udids: Set<String>) throws {
        guard !udids.isEmpty else { return }
        try mutate { $0.removeAll { udids.contains($0.udid) } }
    }

    /// Entries whose worktree is `worktree` or inside it (path-component prefix).
    public func entries(inside worktree: String) throws -> [Entry] {
        read().filter { Ticket.path($0.worktree, isInside: worktree) }
    }

    private func mutate(_ change: (inout [Entry]) -> Void) throws {
        try StoreFiles.createDirectory(root)
        try FileLock.withLock(at: lockPath) {
            // Root temp files are written only under this lock (sims.json); unlocked leftovers are a crashed writer's.
            try StoreFiles.sweepTemps(in: root)
            var entries = read()
            change(&entries)
            try StoreFiles.writeAtomically(try StoreCoding.encoder().encode(entries), to: file)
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
