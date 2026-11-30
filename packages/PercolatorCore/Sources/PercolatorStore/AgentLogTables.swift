import Foundation
internal import GRDB

/// The per-agent logs (#1002): one JSON row per agent, `promptQueue` and `taskLog`. `sessionID` cascades, so a removed
/// session's or project's rows go with it; a row of a session that isn't stored can't be written.
extension DaemonTransaction {
    public func upsertPromptQueue(agentID: String, sessionID: String, json: Data) throws {
        try upsertAgentLog("promptQueue", agentID: agentID, sessionID: sessionID, json: json)
    }

    public func promptQueue(agentID: String) throws -> Data? {
        try agentLog("promptQueue", agentID: agentID)
    }

    public func deletePromptQueue(agentID: String) throws {
        try deleteAgentLog("promptQueue", agentID: agentID)
    }

    public func upsertTaskLog(agentID: String, sessionID: String, json: Data) throws {
        try upsertAgentLog("taskLog", agentID: agentID, sessionID: sessionID, json: json)
    }

    public func taskLog(agentID: String) throws -> Data? {
        try agentLog("taskLog", agentID: agentID)
    }

    public func deleteTaskLog(agentID: String) throws {
        try deleteAgentLog("taskLog", agentID: agentID)
    }

    private func upsertAgentLog(_ table: String, agentID: String, sessionID: String, json: Data) throws {
        try db.execute(sql: """
            INSERT INTO \(table) (agentID, sessionID, json) VALUES (?, ?, ?)
            ON CONFLICT(agentID) DO UPDATE SET sessionID = excluded.sessionID, json = excluded.json
            """, arguments: [agentID, sessionID, json])
    }

    private func agentLog(_ table: String, agentID: String) throws -> Data? {
        try Data.fetchOne(db, sql: "SELECT CAST(json AS BLOB) FROM \(table) WHERE agentID = ?", arguments: [agentID])
    }

    private func deleteAgentLog(_ table: String, agentID: String) throws {
        try db.execute(sql: "DELETE FROM \(table) WHERE agentID = ?", arguments: [agentID])
    }
}
