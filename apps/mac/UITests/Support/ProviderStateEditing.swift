import Foundation
import PercolatorProtocol
import XCTest

/// The daemon database's state rows (#1001: `project`, `session`, one JSON payload each), read and edited through
/// `/usr/bin/sqlite3` (app targets never link the daemon's store). Edits only while the daemon is stopped.
extension TestDaemon {
    /// Every `table` row's payload text (`id` given: that row's only).
    func statePayloads(_ table: String, id: String? = nil) throws -> [String] {
        let filter = id.map { " WHERE id = '\(Self.sqlQuoted($0))'" } ?? ""
        return try sqlite("SELECT hex(json) FROM \(table)\(filter);")
            .split(separator: "\n").compactMap { Self.bytes(hex: String($0)) }.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Rewrites row `id`'s payload as parsed JSON.
    func editStateRow(_ table: String, id: String, _ edit: (inout [String: Any]) throws -> Void) throws {
        let text = try XCTUnwrap(try statePayloads(table, id: id).first, "no \(table) row \(id)")
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], "\(table) \(id) isn't an object")
        try edit(&object)
        let hex = try JSONSerialization.data(withJSONObject: object).map { String(format: "%02X", $0) }.joined()
        _ = try sqlite("UPDATE \(table) SET json = X'\(hex)' WHERE id = '\(Self.sqlQuoted(id))';")
    }

    private static func sqlQuoted(_ value: String) -> String { value.replacingOccurrences(of: "'", with: "''") }

    private static func bytes(hex: String) -> Data? {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}

extension PercolatorUITestCase {
    /// Rewrites `session`'s agents in the stopped daemon's session row to run `provider`. No request makes a session of a
    /// provider the daemon doesn't register, so the row is edited while the daemon is down. A `conversationID` marks the
    /// agents used (as after a first prompt), so its row shows its state.
    func setProvider(_ provider: String, of session: Session, in project: Project, conversationID: String? = nil) throws {
        try daemon.editStateRow("session", id: session.id.description) { stored in
            var agents = try XCTUnwrap(stored["agents"] as? [[String: Any]], "the session has no agents")
            XCTAssertFalse(agents.isEmpty, "the session has no agent")
            for agent in agents.indices {
                agents[agent]["provider"] = provider
                if let conversationID { agents[agent]["conversationID"] = conversationID }
            }
            stored["agents"] = agents
        }
    }
}

extension PercolatorUITestCase {
    /// Rewrites `project`'s default provider in the stopped daemon's project row: no request sets a provider the daemon
    /// doesn't register, which is what a provider removed from the host leaves behind.
    func setDefaultProvider(_ provider: String, of project: Project) throws {
        try daemon.editStateRow("project", id: project.id.description) { $0["defaultProvider"] = provider }
    }
}
