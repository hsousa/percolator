import Foundation
internal import GRDB

/// What a search reads: every conversation, or one project's, session's or agent's.
public enum StoredSearchScope: Sendable, Hashable {
    case everything
    case project(String)
    case session(String)
    case agent(String)
}

/// A row's searchable columns, as the caller derives them from its payload.
public struct StoredSearchColumns: Sendable, Hashable {
    public var text: String?
    public var toolNames: String?
    public var toolInputs: String?

    public init(text: String? = nil, toolNames: String? = nil, toolInputs: String? = nil) {
        self.text = text
        self.toolNames = toolNames
        self.toolInputs = toolInputs
    }
}

/// One matching item row.
public struct StoredSearchHit: Sendable, Hashable {
    public var conversationID: String
    public var agentID: String
    public var sessionID: String
    /// The conversation is still open (not cleared).
    public var isOpen: Bool
    /// How many rows sit below this one in its conversation: the index history pages count by.
    public var ordinal: Int
    public var kind: String
    public var time: Date?
    public var columns: StoredSearchColumns
}

public struct StoredSearchPage: Sendable, Hashable {
    public var hits: [StoredSearchHit]
    /// The newest row the first page could see: pass it back so rows written since don't shift later pages.
    public var newestRowID: Int64
    public var hasMore: Bool
}

extension ConversationStore {
    /// Shortest term the index can find (trigram tokenizer).
    public static let minimumTermLength = 3

    /// Item rows holding every one of `terms` as literal substrings (case and diacritics ignored), best match first, then
    /// newest. Shorter terms than `minimumTermLength` only filter what the longer ones find (ASCII case ignored); with
    /// none long enough, nothing matches. `newestRowID` nil = a first page.
    public func search(
        terms: [String], scope: StoredSearchScope, limit: Int, offset: Int, newestRowID: Int64?
    ) throws -> StoredSearchPage {
        let long = terms.filter { $0.unicodeScalars.count >= Self.minimumTermLength }
        guard !long.isEmpty, limit > 0 else { return StoredSearchPage(hits: [], newestRowID: newestRowID ?? 0, hasMore: false) }
        // Each term one quoted FTS5 string, so nothing in it is query syntax.
        let match = long.map { "\"" + $0.replacing("\"", with: "\"\"") + "\"" }.joined(separator: " AND ")
        return try database.pool.read { db in
            let newest = try newestRowID ?? Int64.fetchOne(db, sql: "SELECT max(id) FROM item") ?? 0
            var clauses = ["search MATCH ?", "item.id <= ?"]
            var arguments: [any DatabaseValueConvertible] = [match, newest]
            switch scope {
            case .everything: break
            case .project(let id):
                clauses.append("conversation.projectID = ?")
                arguments.append(id)
            case .session(let id):
                clauses.append("conversation.sessionID = ?")
                arguments.append(id)
            case .agent(let id):
                clauses.append("conversation.agentID = ?")
                arguments.append(id)
            }
            for term in terms where term.unicodeScalars.count < Self.minimumTermLength {
                clauses.append("""
                    instr(lower(coalesce(item.text, '') || char(10) || coalesce(item.toolNames, '') || char(10) \
                    || coalesce(item.toolInputs, '')), lower(?)) > 0
                    """)
                arguments.append(term)
            }
            // One past the page says whether another follows.
            arguments += [limit + 1, max(offset, 0)] as [any DatabaseValueConvertible]
            let rows = try Row.fetchAll(db, sql: """
                SELECT item.conversationID, item.position, item.kind, item.time, item.text, item.toolNames, item.toolInputs,
                    conversation.agentID, conversation.sessionID, conversation.endedAt IS NULL AS isOpen
                FROM search JOIN item ON item.id = search.rowid
                    JOIN conversation ON conversation.id = item.conversationID
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY bm25(search, 10.0, 4.0, 1.0), coalesce(item.time, conversation.startedAt) DESC, item.id DESC
                LIMIT ? OFFSET ?
                """, arguments: StatementArguments(arguments))
            let hits = try rows.prefix(limit).map { try Self.hit($0, in: db) }
            return StoredSearchPage(hits: hits, newestRowID: newest, hasMore: rows.count > limit)
        }
    }

    /// Empties the search index and fills it again: every indexed (`user`, `assistant`) row's derived columns are replaced
    /// by what `derive` makes of its kind and payload, in one transaction. Other rows are left alone.
    public func rebuildSearchIndex(_ derive: (_ kind: String, _ payload: Data) -> StoredSearchColumns) throws {
        try database.pool.write { db in
            try db.execute(sql: "INSERT INTO search (search) VALUES ('delete-all')")
            var last: Int64 = 0
            // In chunks, so a long history is never in memory at once.
            while true {
                let rows = try Row.fetchAll(
                    db, sql: """
                        SELECT id, kind, payload FROM item WHERE id > ? AND kind IN ('user', 'assistant') ORDER BY id LIMIT 500
                        """, arguments: [last]
                )
                guard let end = rows.last else { return }
                last = end["id"]
                for row in rows {
                    let columns = derive(row["kind"], PayloadCoding.inflate(row["payload"]))
                    try db.execute(
                        sql: "UPDATE item SET text = ?, toolNames = ?, toolInputs = ? WHERE id = ?",
                        arguments: [columns.text, columns.toolNames, columns.toolInputs, row["id"] as Int64]
                    )
                }
            }
        }
    }

    /// The ordinal is counted per returned row only, never for every match being ranked.
    private static func hit(_ row: Row, in db: Database) throws -> StoredSearchHit {
        let conversationID: String = row["conversationID"]
        let position: Int = row["position"]
        let ordinal = try Int.fetchOne(
            db, sql: "SELECT count(*) FROM item WHERE conversationID = ? AND position < ?", arguments: [conversationID, position]
        ) ?? 0
        return StoredSearchHit(
            conversationID: conversationID, agentID: row["agentID"], sessionID: row["sessionID"], isOpen: row["isOpen"],
            ordinal: ordinal, kind: row["kind"], time: (row["time"] as Double?).map(Date.init(timeIntervalSince1970:)),
            columns: StoredSearchColumns(text: row["text"], toolNames: row["toolNames"], toolInputs: row["toolInputs"])
        )
    }
}
