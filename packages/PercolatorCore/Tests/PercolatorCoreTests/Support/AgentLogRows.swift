import Foundation
@testable import PercolatorCore
import PercolatorProtocol
@_spi(Testing) import PercolatorStore

/// The per-agent log rows (#1002) as stored, for tests that look past `PromptQueueLog`/`TaskLog`.
extension DaemonDatabase {
    func queueRow(_ agent: AgentID) throws -> String? {
        try read { try $0.promptQueue(agentID: agent.description) }.map { String(decoding: $0, as: UTF8.self) }
    }

    func taskRow(_ agent: AgentID) throws -> String? {
        try read { try $0.taskLog(agentID: agent.description) }.map { String(decoding: $0, as: UTF8.self) }
    }

    func noteRow(_ agent: AgentID) throws -> String? {
        try read { try $0.agentNote(agentID: agent.description) }.map { String(decoding: $0, as: UTF8.self) }
    }

    func seedNoteRow(_ agent: AgentID, of session: SessionID, _ json: String) throws {
        try write { try $0.upsertAgentNote(agentID: agent.description, sessionID: session.description, json: Data(json.utf8)) }
    }

    /// Stores `json` as the agent's row, as a hand edit or another build would have left it.
    func seedQueueRow(_ agent: AgentID, of session: SessionID, _ json: String) throws {
        try write { try $0.upsertPromptQueue(agentID: agent.description, sessionID: session.description, json: Data(json.utf8)) }
    }

    func seedTaskRow(_ agent: AgentID, of session: SessionID, _ json: String) throws {
        try write { try $0.upsertTaskLog(agentID: agent.description, sessionID: session.description, json: Data(json.utf8)) }
    }

    /// Every delete from `table` fails.
    func failLogDeletes(_ table: String) throws {
        try execute(sql: """
            CREATE TRIGGER fail_\(table)_delete BEFORE DELETE ON \(table) BEGIN SELECT RAISE(ABORT, 'test: deletes fail'); END
            """)
    }

    /// Every insert and update of `table` fails until `allowLogWrites`.
    func failLogWrites(_ table: String) throws {
        try execute(sql: """
            CREATE TRIGGER fail_\(table)_insert BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT, 'test: writes fail'); END;
            CREATE TRIGGER fail_\(table)_update BEFORE UPDATE ON \(table) BEGIN SELECT RAISE(ABORT, 'test: writes fail'); END;
            """)
    }

    func allowLogWrites(_ table: String) throws {
        try execute(sql: "DROP TRIGGER fail_\(table)_insert; DROP TRIGGER fail_\(table)_update")
    }
}

/// A database holding one session, for tests of the logs without a daemon.
struct LogDatabase {
    static let host = HostID(rawValue: "t")
    static let session = SessionID(host: host, local: "s1")

    let temp: TempDir
    let database: DaemonDatabase

    init() throws {
        temp = try TempDir()
        database = try testDatabase(in: temp.url)
        let project = ProjectID(host: Self.host, local: "p1").description
        try database.write { tx in
            try tx.upsertProject(StoredProject(id: project, json: Data("{}".utf8)))
            try tx.upsertSession(StoredSession(id: Self.session.description, projectID: project, json: Data("{}".utf8)))
        }
    }

    var queue: PromptQueueLog { PromptQueueLog(database: database, session: Self.session) }
    var tasks: TaskLog { TaskLog(database: database, session: Self.session) }
    var notes: AgentNoteLog { AgentNoteLog(database: database, session: Self.session) }

    func remove() {
        try? database.close()
        temp.remove()
    }
}
