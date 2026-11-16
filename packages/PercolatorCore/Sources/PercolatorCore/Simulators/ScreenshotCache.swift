import Foundation
import Synchronization
import PercolatorProtocol

/// Full-resolution simulator captures the daemon keeps after returning a downscaled inline copy (#312), read back in
/// chunks with `simulator.screenshot.read`. Files live in a private 0700 directory (0600 each), newest 4 / 256 MiB.
actor ScreenshotCache {
    /// Its executor (#761): adopting, evicting and reading captures are file moves, removals and reads, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.screenshot-cache"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let maxEntries = 4
    static let maxBytes = 256 << 20
    /// Leftover directories of a crashed daemon are swept once they are older than this.
    static let staleAge: TimeInterval = 24 * 3600
    private static let directoryPrefix = "percolator-sim-full-"

    private struct Entry {
        let id: String
        let url: URL
        let size: Int
        let session: SessionID
        let udid: String
    }

    private let root: URL
    private let limits: (entries: Int, bytes: Int)
    private var entries: [Entry] = []
    /// Set by `removeAll()` (service shutdown): a late `adopt` must not recreate the directory and leak a capture.
    private var closed = false

    var entryCount: Int { entries.count }

    init(root: URL = FileManager.default.temporaryDirectory.appending(path: "\(ScreenshotCache.directoryPrefix)\(UUID().uuidString)"),
         limits: (entries: Int, bytes: Int) = (ScreenshotCache.maxEntries, ScreenshotCache.maxBytes)) {
        self.root = root
        self.limits = limits
        Self.sweepOnce(besides: root)
    }

    /// Moves `file` into the cache (0600), evicting oldest entries first. Throws if the move fails.
    func adopt(_ file: URL, size: Int, session: SessionID, udid: String) throws -> SimulatorFullCapture {
        guard !closed else { throw ProtocolError(code: .notFound, message: "The screenshot cache is closed") }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let id = UUID().uuidString
        let destination = root.appending(path: "\(id).png")
        try FileManager.default.moveItem(at: file, to: destination)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        } catch {
            // Never leave an unrecorded (possibly looser-mode) file behind in the cache directory.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        entries.append(Entry(id: id, url: destination, size: size, session: session, udid: udid))
        evict()
        return SimulatorFullCapture(id: id, size: size, path: destination.path)
    }

    /// Bytes `[offset, offset+length)` clamped to the end; `total` = file size. `notFound` for an unknown id or another
    /// session's/device's entry; hostile `offset`/`length` → `invalidRequest`.
    func read(id: String, session: SessionID, udid: String, offset: Int, length: Int) async throws -> SimulatorScreenshotChunk {
        guard (1...SimulatorFullCapture.maxChunkBytes).contains(length), offset >= 0 else {
            throw ProtocolError(code: .invalidRequest, message: "Invalid screenshot range")
        }
        guard !closed, let index = entries.firstIndex(where: { $0.id == id && $0.session == session && $0.udid == udid }) else {
            throw ProtocolError(code: .notFound, message: "No such screenshot")
        }
        let entry = entries[index]
        guard offset <= entry.size else { throw ProtocolError(code: .invalidRequest, message: "Invalid screenshot range") }
        guard let data = await Self.readBytes(entry.url, offset: offset, count: min(length, entry.size - offset)) else {
            entries.removeAll { $0.id == id }
            throw ProtocolError(code: .notFound, message: "No such screenshot")
        }
        return SimulatorScreenshotChunk(data: data, total: entry.size)
    }

    /// Drops every entry and the directory, and closes the cache for good (later `adopt` throws, `read` answers `notFound`).
    func removeAll() {
        closed = true
        entries.removeAll()
        try? FileManager.default.removeItem(at: root)
    }

    private func evict() {
        while entries.count > 1, entries.count > limits.entries || entries.reduce(0, { $0 + $1.size }) > limits.bytes {
            let oldest = entries.removeFirst()
            try? FileManager.default.removeItem(at: oldest.url)
        }
    }

    /// On `BlockingIO`, so a read never holds the cache's queue (nil also for a cancelled caller).
    private static func readBytes(_ url: URL, offset: Int, count: Int) async -> Data? {
        (try? await BlockingIO.run { () -> Data? in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            do {
                try handle.seek(toOffset: UInt64(offset))
                return try handle.read(upToCount: count) ?? Data()
            } catch { return nil }
        }) ?? nil
    }

    /// Parents already swept by this process: the temp dir can hold 100k+ entries, so listing it per cache would stall.
    private static let swept = Mutex<Set<String>>([])

    /// `sweepStale` once per process and parent directory, off the caller's thread.
    private static func sweepOnce(besides root: URL) {
        let parent = root.deletingLastPathComponent()
        guard swept.withLock({ $0.insert(parent.path).inserted }) else { return }
        Task.detached(priority: .background) { sweepStale(in: parent, besides: root) }
    }

    /// Removes sibling cache directories of `parent` untouched for `staleAge` (a crashed daemon's); younger ones may be live.
    static func sweepStale(in parent: URL, besides root: URL) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: parent.path) else { return }
        let cutoff = Date().addingTimeInterval(-staleAge)
        for name in names where name.hasPrefix(directoryPrefix) {
            let url = parent.appending(path: name)
            guard url.standardizedFileURL != root.standardizedFileURL,
                  let modified = (try? fileManager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                  modified < cutoff else { continue }
            try? fileManager.removeItem(at: url)
        }
    }
}
