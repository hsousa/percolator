import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// One session's agents' persisted tasks: a `taskLog` row per agent, `{"entries":[TaskBook.Entry]}`. Daemon-private: it
/// holds prompts and output paths, which never ride `Session`/`session.upserted`. Synchronous.
struct TaskLog: Sendable {
    /// Larger rows are ignored (hand-edited or corrupt state).
    static let maxReadBytes = 8 * 1024 * 1024

    let database: DaemonDatabase
    let session: SessionID

    private struct Row: Encodable {
        var entries: [TaskBook.Entry]
    }

    /// Decodes one entry or nothing, so a bad entry never costs the others.
    private struct LossyEntry: Decodable {
        let entry: TaskBook.Entry?
        init(from decoder: any Decoder) { entry = try? TaskBook.Entry(from: decoder) }
    }

    private struct ReadRow: Decodable {
        var entries: [LossyEntry]?
    }

    func read(_ id: AgentID) -> [TaskBook.Entry] { (try? load(id)) ?? [] }

    /// `read`, but throws when the database can't be read.
    func load(_ id: AgentID) throws -> [TaskBook.Entry] {
        guard let data = try database.read({ try $0.taskLog(agentID: id.description) }), data.count <= Self.maxReadBytes,
              let row = try? PercolatorJSON.decoder().decode(ReadRow.self, from: data)
        else { return [] }
        let entries = (row.entries ?? []).compactMap(\.entry).map { stored -> TaskBook.Entry in
            var entry = stored
            entry.task = entry.task.capped()
            if let path = entry.outputFile, path.utf8.count > TaskBook.maxPathLength { entry.outputFile = nil }
            return entry
        }
        // A hand-edited row may hold one key twice: the last entry is the newer one.
        var seen = Set<String>()
        let unique = entries.reversed().filter { seen.insert($0.task.key).inserted }.reversed()
        return Array(unique.suffix(TaskBook.maxEntries))
    }

    func write(_ entries: [TaskBook.Entry], for id: AgentID) throws {
        let json = try PercolatorJSON.encoder().encode(Row(entries: entries))
        try database.write { try $0.upsertTaskLog(agentID: id.description, sessionID: session.description, json: json) }
    }

    /// Removes the agent's row (idempotent): its conversation was cleared.
    func remove(_ id: AgentID) throws {
        try database.write { try $0.deleteTaskLog(agentID: id.description) }
    }
}
