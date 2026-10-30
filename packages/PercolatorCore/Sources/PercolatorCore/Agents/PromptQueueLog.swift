import Foundation
import PercolatorProtocol

/// One agent's persisted prompt queue: `<project dir>/queue/<agent local id>.json`, `{"version":1,"queue":PromptQueue}`, rewritten
/// whole (0600, temp + rename). Daemon-private: queued prompts never ride `Session`/`session.upserted`. An empty queue has no file.
struct PromptQueueLog: Sendable {
    /// Larger files are ignored (hand-edited or corrupt state). Derived from the queue's limits, so any queue the daemon
    /// accepted (`PromptQueue.maxEncodedBytes`, plus the file's own `version` wrapper) always loads; an item past the limits
    /// in a file within this size is dropped on its own by `PromptQueue`'s decode.
    static let maxReadBytes = PromptQueue.maxEncodedBytes + 1024

    let directory: URL

    private struct File: Codable {
        var version: Int
        var queue: PromptQueue
    }

    private struct ReadFile: Decodable {
        var version: Int?
        var queue: PromptQueue?
    }

    func url(for id: AgentID) -> URL? {
        guard PercolatorPaths.isSafeFileName(id.local) else { return nil }
        return directory.appending(path: "\(id.local).json", directoryHint: .notDirectory)
    }

    /// The stored queue, or an empty one for anything missing, unreadable, oversized, unparseable or from a newer format
    /// (items past the queue's limits are dropped one by one, the rest kept). A non-empty queue comes back paused: the
    /// daemon that held it is gone, so nothing sends it until the person resumes it.
    func read(_ id: AgentID) -> PromptQueue {
        guard let url = url(for: id), let handle = try? FileHandle(forReadingFrom: url) else { return PromptQueue() }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size <= UInt64(Self.maxReadBytes), (try? handle.seek(toOffset: 0)) != nil,
              let data = try? handle.readToEnd(), let file = try? PercolatorJSON.decoder().decode(ReadFile.self, from: data),
              let version = file.version, version <= 1, var queue = file.queue, !queue.isEmpty
        else { return PromptQueue() }
        queue.paused = true
        return queue
    }

    /// Stores `queue`; an empty one removes the file.
    func write(_ queue: PromptQueue, for id: AgentID) throws {
        guard let url = url(for: id) else { return }
        if queue.isEmpty {
            remove(id)
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try PrivateFile.write(try PercolatorJSON.encoder().encode(File(version: 1, queue: queue)), to: url)
    }

    /// Removes the agent's file (idempotent).
    func remove(_ id: AgentID) {
        guard let url = url(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
