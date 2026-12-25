import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// Reads and writes the merge queue's rows (#1590). Synchronous: called on `MergeQueue`'s own queue.
struct MergeQueueStore: Sendable {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "merge-queue")
    let database: DaemonDatabase?

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// Throws when the rows can't be read, so what wasn't read is never written over. An undecodable entry is left out and
    /// stays in place; an undecodable queue record throws (it may hold a pause).
    func load(_ project: ProjectID) throws -> (record: MergeQueueRecord, entries: [MergeQueueEntry]) {
        guard let database else { throw ProtocolError.databaseUnavailable }
        let id = project.description
        let rows = try database.read { (record: try $0.mergeQueue(projectID: id), entries: try $0.mergeQueueEntries(projectID: id)) }
        let decoder = JSONDecoder()
        let record = try rows.record.map { try decoder.decode(MergeQueueRecord.self, from: $0) } ?? MergeQueueRecord()
        let entries = rows.entries.compactMap { row -> MergeQueueEntry? in
            guard let entry = try? decoder.decode(MergeQueueEntry.self, from: row.json), entry.id == row.id,
                  entry.projectID == project, Self.isUsable(entry) else {
                Self.logger.error("Skipped an unreadable merge queue entry \(row.id, privacy: .public)")
                return nil
            }
            return entry
        }
        return (record, entries)
    }

    /// The id names files and a ref, the commits go to git: nothing else than what this daemon writes is taken.
    private static func isUsable(_ entry: MergeQueueEntry) -> Bool {
        let commits = [entry.commit] + [entry.verifiedBase, entry.base, entry.head].compactMap(\.self) + entry.attempted
        return PercolatorPaths.isSafeFileName(entry.id) && commits.allSatisfy(isCommit)
    }

    static func isCommit(_ text: String) -> Bool {
        (text.utf8.count == 40 || text.utf8.count == 64)
            && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// One transaction: all of it or nothing.
    func save(_ project: ProjectID, record: MergeQueueRecord, entries: [MergeQueueEntry], deleting deleted: [String] = []) throws {
        guard let database else { throw ProtocolError.databaseUnavailable }
        let encoder = Self.encoder()
        let recordJSON = try encoder.encode(record)
        let rows = try entries.map { (id: $0.id, json: try encoder.encode($0)) }
        try database.write { tx in
            try tx.upsertMergeQueue(projectID: project.description, json: recordJSON)
            for row in rows { try tx.upsertMergeQueueEntry(id: row.id, projectID: project.description, json: row.json) }
            for id in deleted { try tx.deleteMergeQueueEntry(id: id) }
        }
    }
}
