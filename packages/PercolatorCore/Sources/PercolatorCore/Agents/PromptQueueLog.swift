import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// One session's agents' persisted prompt queues: a `promptQueue` row per agent, `{"queue":PromptQueue,"resume":Bool?}`.
/// Daemon-private: queued prompts never ride `Session`/`session.upserted`. An empty queue has no row. Synchronous.
/// `"resume": true` (#494): written by a drain just before its restart, so the next daemon loads the queue as it was (running).
struct PromptQueueLog: Sendable {
    /// Larger rows are ignored (hand-edited or corrupt state). Derived from the queue's limits, so any queue the daemon
    /// accepted (`PromptQueue.maxEncodedBytes`, plus the row's own wrapper) always loads; an item past the limits in a row
    /// within this size is dropped on its own by `PromptQueue`'s decode.
    static let maxReadBytes = PromptQueue.maxEncodedBytes + 1024

    let database: DaemonDatabase
    let session: SessionID

    fileprivate struct Row: Codable {
        var queue: PromptQueue
        var resume: Bool?
    }

    private struct ReadRow: Decodable {
        var queue: PromptQueue?
        var resume: Bool?

        private enum CodingKeys: String, CodingKey { case queue, resume }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            queue = try container.decodeIfPresent(PromptQueue.self, forKey: .queue)
            // A wrong-typed flag is no flag: the queue loads paused, as any other.
            resume = (try? container.decodeIfPresent(Bool.self, forKey: .resume)) ?? nil
        }
    }

    /// The stored queue, or an empty one for anything missing, unreadable, oversized or unparseable (items past the
    /// queue's limits are dropped one by one, the rest kept). A non-empty queue comes back paused: the daemon that held it
    /// is gone, so nothing sends it until the person resumes it. One a drain held for its restart (`resume`) comes back as
    /// stored.
    func read(_ id: AgentID) -> PromptQueue { (try? load(id)) ?? PromptQueue() }

    /// `read`, but throws when the database can't be read: that queue isn't known to be empty, so nothing may replace it.
    func load(_ id: AgentID) throws -> PromptQueue {
        guard let data = try database.read({ try $0.promptQueue(agentID: id.description) }),
              let row = Self.decode(data), var queue = row.queue, !queue.isEmpty
        else { return PromptQueue() }
        if row.resume != true { queue.paused = true }
        // The process a delivered prompt went to is gone, and no turn read it (its row would have taken it out).
        queue.items = queue.items.map(\.undelivered)
        return queue
    }

    /// Stores `queue`; an empty one removes the row. `resume`: load it as stored after the restart a drain is about to
    /// make. `dispatching`: the prompt being started as a turn; it stays stored, at the head, until the transaction that
    /// records its conversation row removes it (`dequeuePrompt`), and a queue holding it loads paused.
    func write(_ queue: PromptQueue, for id: AgentID, resume: Bool = false, dispatching: QueuedPrompt? = nil) throws {
        try database.write { tx in
            var stored = queue
            var resume = resume
            if let dispatching,
               try tx.promptQueue(agentID: id.description).flatMap(Self.decode)?.queue?.items.contains(where: { $0.id == dispatching.id }) == true {
                stored.items.insert(dispatching, at: 0)
                resume = false
            }
            try tx.store(Row(queue: stored, resume: resume ? true : nil), agent: id, session: session)
        }
    }

    private struct UnreadableRow: Error {}

    /// The attachments the agent's stored queue references (none without a row); throws on a row holding no readable queue.
    static func attachments(queuedFor id: AgentID, in database: DaemonDatabase) throws -> Set<AttachmentID> {
        guard let data = try database.read({ try $0.promptQueue(agentID: id.description) }) else { return [] }
        guard let queue = decode(data)?.queue else { throw UnreadableRow() }
        return Set(queue.items.flatMap { $0.attachments ?? [] }.map(\.id))
    }

    /// Removes the agent's row (idempotent).
    func remove(_ id: AgentID) throws {
        try database.write { try $0.deletePromptQueue(agentID: id.description) }
    }

    fileprivate static func decode(_ data: Data) -> (queue: PromptQueue?, resume: Bool?)? {
        guard data.count <= maxReadBytes, let row = try? PercolatorJSON.decoder().decode(ReadRow.self, from: data) else { return nil }
        return (row.queue, row.resume)
    }
}

extension DaemonTransaction {
    fileprivate func store(_ row: PromptQueueLog.Row, agent: AgentID, session: SessionID) throws {
        if row.queue.isEmpty {
            try deletePromptQueue(agentID: agent.description)
        } else {
            try upsertPromptQueue(
                agentID: agent.description, sessionID: session.description, json: try PercolatorJSON.encoder().encode(row)
            )
        }
    }

    /// Takes prompt `id` out of the agent's stored queue, in the transaction that records the turn it started (#1002).
    /// No row, or one without it: nothing to do.
    func dequeuePrompt(_ id: String, of agent: AgentID, in session: SessionID) throws {
        guard let data = try promptQueue(agentID: agent.description), let row = PromptQueueLog.decode(data), var queue = row.queue,
              queue.items.contains(where: { $0.id == id }) else { return }
        queue.items.removeAll { $0.id == id }
        try store(PromptQueueLog.Row(queue: queue, resume: row.resume), agent: agent, session: session)
    }
}
