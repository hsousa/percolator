import Foundation
import PercolatorProtocol

/// One agent's persisted tasks: `<project dir>/tasks/<agent local id>.json`, `{"version":1,"entries":[TaskBook.Entry]}`, rewritten
/// whole (0600, temp + rename). Daemon-private: it holds prompts and output paths, which never ride `Session`/`session.upserted`.
struct TaskLog: Sendable {
    /// Larger files are ignored (hand-edited or corrupt state).
    static let maxReadBytes = 8 * 1024 * 1024

    let directory: URL

    private struct File: Codable {
        var version: Int
        var entries: [TaskBook.Entry]
    }

    /// Decodes one entry or nothing, so a bad entry never costs the others.
    private struct LossyEntry: Decodable {
        let entry: TaskBook.Entry?
        init(from decoder: any Decoder) { entry = try? TaskBook.Entry(from: decoder) }
    }

    private struct ReadFile: Decodable {
        var entries: [LossyEntry]?
    }

    func url(for id: AgentID) -> URL? {
        guard PercolatorPaths.isSafeFileName(id.local) else { return nil }
        return directory.appending(path: "\(id.local).json", directoryHint: .notDirectory)
    }

    func read(_ id: AgentID) -> [TaskBook.Entry] {
        guard let url = url(for: id), let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size <= UInt64(Self.maxReadBytes), (try? handle.seek(toOffset: 0)) != nil,
              let data = try? handle.readToEnd(), let file = try? PercolatorJSON.decoder().decode(ReadFile.self, from: data)
        else { return [] }
        let entries = (file.entries ?? []).compactMap(\.entry).map { stored -> TaskBook.Entry in
            var entry = stored
            entry.task = entry.task.capped()
            if let path = entry.outputFile, path.utf8.count > TaskBook.maxPathLength { entry.outputFile = nil }
            return entry
        }
        // A hand-edited file may hold one key twice: the last entry is the newer one.
        var seen = Set<String>()
        let unique = entries.reversed().filter { seen.insert($0.task.key).inserted }.reversed()
        return Array(unique.suffix(TaskBook.maxEntries))
    }

    func write(_ entries: [TaskBook.Entry], for id: AgentID) throws {
        guard let url = url(for: id) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try PrivateFile.write(try PercolatorJSON.encoder().encode(File(version: 1, entries: entries)), to: url)
    }

    /// Removes the agent's file (idempotent): its conversation was cleared.
    func remove(_ id: AgentID) {
        guard let url = url(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
