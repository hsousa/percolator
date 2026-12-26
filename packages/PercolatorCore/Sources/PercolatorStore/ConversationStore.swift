import Foundation
internal import GRDB

/// Who a conversation belongs to: plain ids (wire `"host:local"` strings), so this module needs no Percolator types.
public struct ConversationOwner: Sendable, Hashable {
    public var agentID: String
    public var sessionID: String
    public var projectID: String
    public var provider: String

    public init(agentID: String, sessionID: String, projectID: String, provider: String) {
        self.agentID = agentID
        self.sessionID = sessionID
        self.projectID = projectID
        self.provider = provider
    }
}

/// One conversation (ADR 0028): our own id; the provider's id once known; a fork's parent and cut.
public struct ConversationRecord: Sendable, Hashable {
    public var id: String
    public var owner: ConversationOwner
    public var providerConversationID: String?
    public var parentID: String?
    /// Last position copied from the parent (a fork); nil otherwise.
    public var cutPosition: Int?
    public var startedAt: Date
    /// Set by `agent.clear` (the agent's next write opens a new conversation); nil while open.
    public var endedAt: Date?
    /// The provider's latest session header (`AgentSessionInfo` JSON), written at each session start; nil before one.
    public var info: Data?

    public init(
        id: String, owner: ConversationOwner, providerConversationID: String? = nil, parentID: String? = nil,
        cutPosition: Int? = nil, startedAt: Date, endedAt: Date? = nil, info: Data? = nil
    ) {
        self.id = id
        self.owner = owner
        self.providerConversationID = providerConversationID
        self.parentID = parentID
        self.cutPosition = cutPosition
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.info = info
    }
}

/// An item row. `payload` is the item's JSON; the other fields are derived from it by the caller.
public struct StoredItem: Sendable, Hashable {
    public var position: Int
    /// Daemon order within the conversation, across items and tool results; assigned at first insert, kept on rewrite.
    public var seq: Int
    public var kind: String
    public var time: Date?
    public var messageID: String?
    public var text: String?
    public var toolNames: String?
    public var toolInputs: String?
    public var payload: Data

    public init(
        position: Int, seq: Int = 0, kind: String, time: Date? = nil, messageID: String? = nil, text: String? = nil,
        toolNames: String? = nil, toolInputs: String? = nil, payload: Data
    ) {
        self.position = position
        self.seq = seq
        self.kind = kind
        self.time = time
        self.messageID = messageID
        self.text = text
        self.toolNames = toolNames
        self.toolInputs = toolInputs
        self.payload = payload
    }
}

/// A picture a tool result references by content hash.
public struct StoredBlob: Sendable, Hashable {
    public var sha256: String
    public var mime: String
    public var data: Data

    public init(sha256: String, mime: String, data: Data) {
        self.sha256 = sha256
        self.mime = mime
        self.data = data
    }
}

/// A tool result row. `blobs` are written with it (deduplicated by hash); read back, only `blobHashes` are filled.
public struct StoredToolResult: Sendable, Hashable {
    public var toolUseID: String
    public var seq: Int
    public var isError: Bool
    /// When it was written; nil once its output is aged out (`ageOutToolResults`), or never known.
    public var time: Date?
    public var payload: Data
    public var blobs: [StoredBlob]
    public var blobHashes: [String]

    public init(
        toolUseID: String, seq: Int = 0, isError: Bool, time: Date? = nil, payload: Data, blobs: [StoredBlob] = [],
        blobHashes: [String] = []
    ) {
        self.toolUseID = toolUseID
        self.seq = seq
        self.isError = isError
        self.time = time
        self.payload = payload
        self.blobs = blobs
        self.blobHashes = blobHashes
    }
}

public enum ConversationWrite: Sendable, Hashable {
    /// Inserted at its position, or rewritten in place (seq and row id kept).
    case item(StoredItem)
    /// Inserted by tool-use id, or rewritten in place.
    case toolResult(StoredToolResult)
}

/// The conversation tables of a `DaemonDatabase` (ADR 0028). Synchronous: callers run it on `BlockingIO`, from one
/// store actor (the only writer).
public struct ConversationStore: Sendable {
    let database: DaemonDatabase

    public init(_ database: DaemonDatabase) {
        self.database = database
    }

    private var pool: DatabasePool { database.pool }

    // MARK: Conversations

    /// The agent's open conversation, or a new one with `id` when it has none.
    public func openConversation(for owner: ConversationOwner, newID id: String, at date: Date) throws -> ConversationRecord {
        try pool.write { db in
            if let open = try Self.openRecord(agentID: owner.agentID, in: db) { return open }
            let record = ConversationRecord(id: id, owner: owner, startedAt: date)
            try Self.insert(record, in: db)
            return record
        }
    }

    public func openConversation(agentID: String) throws -> ConversationRecord? {
        try pool.read { try Self.openRecord(agentID: agentID, in: $0) }
    }

    public func conversation(_ id: String) throws -> ConversationRecord? {
        try pool.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM conversation WHERE id = ?", arguments: [id]).map(Self.record)
        }
    }

    /// The session's most recently started conversation, of any of its agents; nil when it has none.
    public func latestConversation(sessionID: String) throws -> ConversationRecord? {
        try pool.read { db in
            try Row.fetchOne(db, sql: """
                SELECT * FROM conversation WHERE sessionID = ? ORDER BY startedAt DESC, rowid DESC LIMIT 1
                """, arguments: [sessionID]).map(Self.record)
        }
    }

    /// Every conversation of the agent, oldest first.
    public func conversations(agentID: String) throws -> [ConversationRecord] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM conversation WHERE agentID = ? ORDER BY startedAt, rowid", arguments: [agentID])
                .map(Self.record)
        }
    }

    /// Records the provider's id; a no-op when another conversation already has it (unique per provider).
    public func setProviderConversationID(_ providerID: String, of id: String) throws {
        try pool.write { db in
            try db.execute(
                sql: "UPDATE OR IGNORE conversation SET providerConversationID = ? WHERE id = ?", arguments: [providerID, id]
            )
        }
    }

    public func setInfo(_ info: Data, of id: String) throws {
        try pool.write { db in
            try db.execute(sql: "UPDATE conversation SET info = ? WHERE id = ?", arguments: [info, id])
        }
    }

    public func endConversation(_ id: String, at date: Date) throws {
        try pool.write { db in
            try db.execute(
                sql: "UPDATE conversation SET endedAt = ? WHERE id = ? AND endedAt IS NULL",
                arguments: [date.timeIntervalSince1970, id]
            )
        }
    }

    // MARK: Rows

    /// Writes `writes` to conversation `id` in one transaction, in order.
    public func write(_ writes: [ConversationWrite], to id: String) throws {
        guard !writes.isEmpty else { return }
        try database.write { try $0.writeConversation(writes, to: id) }
    }

    fileprivate static func apply(_ writes: [ConversationWrite], to id: String, in db: Database) throws {
        var seq = try maxSeq(of: id, in: db)
        for write in writes {
            switch write {
            case .item(let item): try upsert(item, into: id, nextSeq: &seq, in: db)
            case .toolResult(let result): try upsert(result, into: id, nextSeq: &seq, in: db)
            }
        }
    }

    /// One past the highest item position; 0 for an empty conversation.
    public func nextPosition(of id: String) throws -> Int {
        try pool.read { db in
            try Int.fetchOne(db, sql: "SELECT max(position) FROM item WHERE conversationID = ?", arguments: [id]).map { $0 + 1 } ?? 0
        }
    }

    public func items(of id: String) throws -> [StoredItem] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM item WHERE conversationID = ? ORDER BY position", arguments: [id]).map(Self.item)
        }
    }

    /// The conversation's `kind` rows at or after `position`, in order.
    public func items(of id: String, kind: String, from position: Int) throws -> [StoredItem] {
        try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM item WHERE conversationID = ? AND kind = ? AND position >= ? ORDER BY position
                """, arguments: [id, kind, position]).map(Self.item)
        }
    }

    /// The newest rows below ordinal `before` (a row's ordinal = how many rows sit below it by position; all rows when nil),
    /// oldest first: at most `maxCount`, and only while their payloads fit `maxBytes`, except that the newest one always
    /// comes (a row bigger than the budget must still page). `firstOrdinal` is the first returned row's ordinal. Ordinals,
    /// not positions, so a gap in the positions (a lost write) never shifts what a reader counts.
    public func items(of id: String, beforeOrdinal before: Int?, maxBytes: Int, maxCount: Int?) throws -> (firstOrdinal: Int, items: [StoredItem]) {
        try pool.read { db in
            let total = try Self.itemCount(of: id, in: db)
            let end = min(max(before ?? total, 0), total)
            let cutoff = try Self.position(atOrdinal: end, of: id, in: db) ?? Int.max
            let cursor = try Row.fetchCursor(db, sql: """
                SELECT * FROM item WHERE conversationID = ? AND position < ? ORDER BY position DESC
                """, arguments: [id, cutoff])
            var rows: [StoredItem] = []
            var bytes = 0
            while let row = try cursor.next() {
                if let maxCount, rows.count >= maxCount { break }
                let item = Self.item(row)
                bytes += item.payload.count
                if bytes > maxBytes, !rows.isEmpty { break }
                rows.append(item)
            }
            return (end - rows.count, rows.reversed())
        }
    }

    /// Up to `limit` of the conversation's `kind` rows below ordinal `before` and above position `after` (from the start
    /// when nil), oldest first: a scan of the rows below a point in chunks, payloads of one kind only.
    public func items(of id: String, kind: String, beforeOrdinal before: Int, after: Int?, limit: Int) throws -> [StoredItem] {
        try pool.read { db in
            let cutoff = try Self.position(atOrdinal: max(before, 0), of: id, in: db) ?? Int.max
            return try Row.fetchAll(db, sql: """
                SELECT * FROM item WHERE conversationID = ? AND kind = ? AND position > ? AND position < ? ORDER BY position LIMIT ?
                """, arguments: [id, kind, after ?? -1, cutoff, limit]).map(Self.item)
        }
    }

    /// The ordinal of the newest `kind` row below ordinal `before` that `matches`, read newest first; nil when none does.
    public func lastOrdinal(of id: String, kind: String, beforeOrdinal before: Int, where matches: (StoredItem) -> Bool) throws -> Int? {
        try pool.read { db in
            let cutoff = try Self.position(atOrdinal: max(before, 0), of: id, in: db) ?? Int.max
            let cursor = try Row.fetchCursor(db, sql: """
                SELECT * FROM item WHERE conversationID = ? AND kind = ? AND position < ? ORDER BY position DESC
                """, arguments: [id, kind, cutoff])
            while let row = try cursor.next() {
                let item = Self.item(row)
                guard matches(item) else { continue }
                return try Int.fetchOne(db, sql: "SELECT count(*) FROM item WHERE conversationID = ? AND position < ?",
                                        arguments: [id, item.position])
            }
            return nil
        }
    }

    /// How many rows the conversation has (its ordinals run `0..<count`).
    public func itemCount(of id: String) throws -> Int {
        try pool.read { try Self.itemCount(of: id, in: $0) }
    }

    /// Up to `count` rows from ordinal `start` on, oldest first.
    public func items(of id: String, fromOrdinal start: Int, count: Int) throws -> [StoredItem] {
        try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM item WHERE conversationID = ? ORDER BY position LIMIT ? OFFSET ?
                """, arguments: [id, max(count, 0), max(start, 0)]).map(Self.item)
        }
    }

    private static func itemCount(of id: String, in db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT count(*) FROM item WHERE conversationID = ?", arguments: [id]) ?? 0
    }

    /// The position of the row with `ordinal`; nil past the last row.
    private static func position(atOrdinal ordinal: Int, of id: String, in db: Database) throws -> Int? {
        try Int.fetchOne(db, sql: """
            SELECT position FROM item WHERE conversationID = ? ORDER BY position LIMIT 1 OFFSET ?
            """, arguments: [id, ordinal])
    }

    /// The conversation's newest `kind` row; nil when it has none.
    public func lastItem(of id: String, kind: String) throws -> StoredItem? {
        try pool.read { db in
            try Row.fetchOne(db, sql: """
                SELECT * FROM item WHERE conversationID = ? AND kind = ? ORDER BY position DESC LIMIT 1
                """, arguments: [id, kind]).map(Self.item)
        }
    }

    public func toolResults(of id: String) throws -> [StoredToolResult] {
        try pool.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM toolResult WHERE conversationID = ? ORDER BY seq", arguments: [id])
            return try rows.map { try Self.withBlobHashes($0, in: db) }
        }
    }

    /// The results of `toolUseIDs` the conversation has, in seq order.
    public func toolResults(of id: String, toolUseIDs: [String]) throws -> [StoredToolResult] {
        guard !toolUseIDs.isEmpty else { return [] }
        return try pool.read { db in
            var found: [Row] = []
            // Chunked: SQLite caps bound parameters.
            for start in stride(from: 0, to: toolUseIDs.count, by: 500) {
                let chunk = Array(toolUseIDs[start..<min(start + 500, toolUseIDs.count)])
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                found += try Row.fetchAll(db, sql: """
                    SELECT * FROM toolResult WHERE conversationID = ? AND toolUseID IN (\(marks))
                    """, arguments: StatementArguments([id] + chunk))
            }
            return try found.sorted { ($0["seq"] as Int) < ($1["seq"] as Int) }.map { try Self.withBlobHashes($0, in: db) }
        }
    }

    public func blob(_ sha256: String) throws -> StoredBlob? {
        try pool.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM blob WHERE sha256 = ?", arguments: [sha256]).map {
                StoredBlob(sha256: $0["sha256"], mime: $0["mime"], data: $0["data"])
            }
        }
    }

    /// The (conversation, position) of the newest item carrying `messageID` among the agent's conversations.
    public func locate(messageID: String, agentID: String) throws -> (conversationID: String, position: Int)? {
        try pool.read { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT item.conversationID, item.position FROM item JOIN conversation ON conversation.id = item.conversationID
                WHERE item.messageID = ? AND conversation.agentID = ? ORDER BY conversation.startedAt DESC LIMIT 1
                """, arguments: [messageID, agentID])
            return row.map { ($0[0], $0[1]) }
        }
    }

    /// Position of the first item of `kind` at or after `position`; nil when none.
    public func firstPosition(of kinds: [String], from position: Int, in id: String) throws -> Int? {
        try pool.read { db in
            let marks = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
            return try Int.fetchOne(db, sql: """
                SELECT min(position) FROM item WHERE conversationID = ? AND kind IN (\(marks)) AND position >= ?
                """, arguments: StatementArguments([id] + kinds + [position] as [any DatabaseValueConvertible]))
        }
    }

    // MARK: Fork

    /// Creates `record` (open, parent = `source`, cut = `position`) holding copies of `source`'s items up to and including
    /// `position` and the tool results written before that item; their seqs are kept. Fails if the agent already has an
    /// open conversation.
    public func fork(_ source: String, through position: Int, into record: ConversationRecord) throws {
        var forked = record
        forked.parentID = source
        forked.cutPosition = position
        forked.endedAt = nil
        try pool.write { db in
            try Self.insert(forked, in: db)
            // The fork shows its source's header until its own first session start.
            try db.execute(
                sql: "UPDATE conversation SET info = (SELECT info FROM conversation WHERE id = ?) WHERE id = ? AND info IS NULL",
                arguments: [source, forked.id]
            )
            let cutSeq = try Int.fetchOne(
                db, sql: "SELECT seq FROM item WHERE conversationID = ? AND position = ?", arguments: [source, position]
            ) ?? -1
            try db.execute(sql: """
                INSERT INTO item (conversationID, position, seq, kind, time, messageID, text, toolNames, toolInputs, payload)
                SELECT ?, position, seq, kind, time, messageID, text, toolNames, toolInputs, payload
                FROM item WHERE conversationID = ? AND position <= ?
                """, arguments: [forked.id, source, position])
            let results = try Row.fetchAll(
                db, sql: "SELECT * FROM toolResult WHERE conversationID = ? AND seq < ? ORDER BY seq", arguments: [source, cutSeq]
            )
            for row in results {
                let oldID: Int64 = row["id"]
                try db.execute(sql: """
                    INSERT INTO toolResult (conversationID, toolUseID, seq, isError, time, payload) VALUES (?, ?, ?, ?, ?, ?)
                    """, arguments: [forked.id, row["toolUseID"], row["seq"], row["isError"], row["time"], row["payload"]])
                let newID = db.lastInsertedRowID
                try db.execute(
                    sql: "INSERT INTO blobRef (resultID, sha256) SELECT ?, sha256 FROM blobRef WHERE resultID = ?",
                    arguments: [newID, oldID]
                )
            }
        }
    }

    // MARK: Age-out

    /// Replaces the output of every tool result written before `cutoff` with what `replace` makes of its payload (nil =
    /// leave it, offered again next time) and drops its pictures; the row, its seq and `isError` stay. An aged row's
    /// `time` goes nil, so it ages once; a later rewrite of it starts over. In chunks, one transaction each, so a long
    /// history never holds the writer for long; `stop` true ends it between chunks (shutdown). Returns how many were aged.
    public func ageOutToolResults(
        writtenBefore cutoff: Date, stop: () -> Bool = { false }, replace: (Data) -> Data?
    ) throws -> Int {
        var aged = 0
        var last: Int64 = 0
        var done = false
        while !done, !stop() {
            let count: Int
            (done, count, last) = try pool.write { db -> (Bool, Int, Int64) in
                let rows = try Row.fetchAll(db, sql: """
                    SELECT id, payload FROM toolResult WHERE time < ? AND id > ? ORDER BY id LIMIT 200
                    """, arguments: [cutoff.timeIntervalSince1970, last])
                guard let end = rows.last?["id"] as Int64? else { return (true, 0, last) }
                var count = 0
                for row in rows {
                    let id: Int64 = row["id"]
                    guard let payload = replace(PayloadCoding.inflate(row["payload"])) else { continue }
                    try db.execute(
                        sql: "UPDATE toolResult SET payload = ?, time = NULL WHERE id = ?", arguments: [try PayloadCoding.deflate(payload), id]
                    )
                    let hashes = try String.fetchAll(db, sql: "SELECT sha256 FROM blobRef WHERE resultID = ?", arguments: [id])
                    try db.execute(sql: "DELETE FROM blobRef WHERE resultID = ?", arguments: [id])
                    try Self.deleteUnreferenced(hashes, in: db)
                    count += 1
                }
                return (false, count, end)
            }
            aged += count
        }
        return aged
    }

    // MARK: Deletes

    /// Deletes one conversation. Children keep their rows, their parent link goes.
    public func deleteConversation(_ id: String) throws {
        _ = try delete(where: "id = ?", [id])
    }

    /// Deletes every conversation of the project (`removeProject`); returns how many.
    @discardableResult
    public func deleteConversations(projectID: String) throws -> Int {
        try delete(where: "projectID = ?", [projectID])
    }

    /// Deletes every conversation of the session (a failed create's `removeSession`); returns how many.
    @discardableResult
    public func deleteConversations(sessionID: String) throws -> Int {
        try delete(where: "sessionID = ?", [sessionID])
    }

    private func delete(where clause: String, _ arguments: StatementArguments) throws -> Int {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM conversation WHERE \(clause)", arguments: arguments)
            let count = db.changesCount
            // Pictures no remaining result references.
            try db.execute(sql: "DELETE FROM blob WHERE NOT EXISTS (SELECT 1 FROM blobRef WHERE blobRef.sha256 = blob.sha256)")
            return count
        }
    }

    // MARK: Internals

    private static func openRecord(agentID: String, in db: Database) throws -> ConversationRecord? {
        try Row.fetchOne(db, sql: "SELECT * FROM conversation WHERE agentID = ? AND endedAt IS NULL", arguments: [agentID]).map(record)
    }

    private static func insert(_ record: ConversationRecord, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO conversation (id, agentID, sessionID, projectID, provider, providerConversationID, parentID, cutPosition,
                startedAt, endedAt, info) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                record.id, record.owner.agentID, record.owner.sessionID, record.owner.projectID, record.owner.provider,
                record.providerConversationID, record.parentID, record.cutPosition, record.startedAt.timeIntervalSince1970,
                record.endedAt?.timeIntervalSince1970, record.info,
            ])
    }

    private static func record(_ row: Row) -> ConversationRecord {
        ConversationRecord(
            id: row["id"],
            owner: ConversationOwner(agentID: row["agentID"], sessionID: row["sessionID"], projectID: row["projectID"], provider: row["provider"]),
            providerConversationID: row["providerConversationID"], parentID: row["parentID"], cutPosition: row["cutPosition"],
            startedAt: Date(timeIntervalSince1970: row["startedAt"]),
            endedAt: (row["endedAt"] as Double?).map(Date.init(timeIntervalSince1970:)), info: row["info"]
        )
    }

    private static func item(_ row: Row) -> StoredItem {
        StoredItem(
            position: row["position"], seq: row["seq"], kind: row["kind"],
            time: (row["time"] as Double?).map(Date.init(timeIntervalSince1970:)), messageID: row["messageID"], text: row["text"],
            toolNames: row["toolNames"], toolInputs: row["toolInputs"], payload: PayloadCoding.inflate(row["payload"])
        )
    }

    private static func withBlobHashes(_ row: Row, in db: Database) throws -> StoredToolResult {
        var result = toolResult(row)
        result.blobHashes = try String.fetchAll(
            db, sql: "SELECT sha256 FROM blobRef WHERE resultID = ? ORDER BY rowid", arguments: [row["id"] as Int64]
        )
        return result
    }

    private static func toolResult(_ row: Row) -> StoredToolResult {
        StoredToolResult(
            toolUseID: row["toolUseID"], seq: row["seq"], isError: row["isError"],
            time: (row["time"] as Double?).map(Date.init(timeIntervalSince1970:)), payload: PayloadCoding.inflate(row["payload"])
        )
    }

    /// Deletes the pictures among `hashes` no result references any more.
    private static func deleteUnreferenced(_ hashes: [String], in db: Database) throws {
        for hash in hashes {
            try db.execute(
                sql: "DELETE FROM blob WHERE sha256 = ? AND NOT EXISTS (SELECT 1 FROM blobRef WHERE blobRef.sha256 = ?)",
                arguments: [hash, hash]
            )
        }
    }

    private static func maxSeq(of id: String, in db: Database) throws -> Int {
        let items = try Int.fetchOne(db, sql: "SELECT max(seq) FROM item WHERE conversationID = ?", arguments: [id]) ?? -1
        let results = try Int.fetchOne(db, sql: "SELECT max(seq) FROM toolResult WHERE conversationID = ?", arguments: [id]) ?? -1
        return max(items, results)
    }

    private static func upsert(_ item: StoredItem, into id: String, nextSeq seq: inout Int, in db: Database) throws {
        let existing = try Int.fetchOne(
            db, sql: "SELECT seq FROM item WHERE conversationID = ? AND position = ?", arguments: [id, item.position]
        )
        let arguments: StatementArguments = [
            item.kind, item.time?.timeIntervalSince1970, item.messageID, item.text, item.toolNames, item.toolInputs,
            try PayloadCoding.deflate(item.payload),
        ]
        if existing != nil {
            try db.execute(sql: """
                UPDATE item SET kind = ?, time = ?, messageID = ?, text = ?, toolNames = ?, toolInputs = ?, payload = ?
                WHERE conversationID = ? AND position = ?
                """, arguments: arguments + [id, item.position])
        } else {
            seq += 1
            try db.execute(sql: """
                INSERT INTO item (kind, time, messageID, text, toolNames, toolInputs, payload, conversationID, position, seq)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: arguments + [id, item.position, seq])
        }
    }

    private static func upsert(_ result: StoredToolResult, into id: String, nextSeq seq: inout Int, in db: Database) throws {
        for blob in result.blobs {
            try db.execute(
                sql: "INSERT OR IGNORE INTO blob (sha256, mime, data) VALUES (?, ?, ?)", arguments: [blob.sha256, blob.mime, blob.data]
            )
        }
        let rowID: Int64
        var dropped: [String] = []
        let payload = try PayloadCoding.deflate(result.payload)
        let time = result.time?.timeIntervalSince1970
        if let existing = try Int64.fetchOne(
            db, sql: "SELECT id FROM toolResult WHERE conversationID = ? AND toolUseID = ?", arguments: [id, result.toolUseID]
        ) {
            try db.execute(
                sql: "UPDATE toolResult SET isError = ?, time = ?, payload = ? WHERE id = ?", arguments: [result.isError, time, payload, existing]
            )
            dropped = try String.fetchAll(db, sql: "SELECT sha256 FROM blobRef WHERE resultID = ?", arguments: [existing])
            try db.execute(sql: "DELETE FROM blobRef WHERE resultID = ?", arguments: [existing])
            rowID = existing
        } else {
            seq += 1
            try db.execute(sql: """
                INSERT INTO toolResult (conversationID, toolUseID, seq, isError, time, payload) VALUES (?, ?, ?, ?, ?, ?)
                """, arguments: [id, result.toolUseID, seq, result.isError, time, payload])
            rowID = db.lastInsertedRowID
        }
        for hash in Set(result.blobs.map(\.sha256)).sorted() {
            try db.execute(sql: "INSERT OR IGNORE INTO blobRef (resultID, sha256) VALUES (?, ?)", arguments: [rowID, hash])
        }
        // A rewrite may have dropped a picture only this result held.
        try deleteUnreferenced(dropped, in: db)
    }
}

extension DaemonTransaction {
    /// `ConversationStore.write` inside a transaction that also writes other rows (a dispatched prompt's row and its
    /// removal from the queue, #1002).
    public func writeConversation(_ writes: [ConversationWrite], to id: String) throws {
        try ConversationStore.apply(writes, to: id, in: db)
    }
}
