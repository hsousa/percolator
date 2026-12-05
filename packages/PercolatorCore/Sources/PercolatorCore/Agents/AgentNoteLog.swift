import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// One session's agents' one-time notes for their next prompt (#758): an `agentNote` row per agent. Daemon-private (never on
/// `Session`/the wire), read at every turn start so a note armed before a restart is still sent. Synchronous.
struct AgentNoteLog: Sendable {
    /// The session moved from `from` to `to` (unarchive into another pool slot, #749): the conversation still names `from`.
    struct Move: Codable, Hashable, Sendable {
        var from: String
        var to: String
    }

    /// Larger rows are ignored (hand-edited or corrupt state).
    static let maxReadBytes = 64 * 1024

    let database: DaemonDatabase
    let session: SessionID

    private struct Row: Codable {
        var moved: Move?
    }

    /// The agent's pending move, nil when none (or the row can't be read).
    func move(of id: AgentID) -> Move? {
        guard let data = try? database.read({ try $0.agentNote(agentID: id.description) }), data.count <= Self.maxReadBytes,
              let row = try? PercolatorJSON.decoder().decode(Row.self, from: data), let move = row.moved,
              !move.from.isEmpty, !move.to.isEmpty, move.from != move.to
        else { return nil }
        return move
    }

    /// Arms the note for a move from `from` to `to`. A note not yet sent keeps its own `from` (the conversation only knows the
    /// first folder); a move back there drops it.
    func noteMove(of id: AgentID, from: String, to: String) throws {
        let origin = move(of: id)?.from ?? from
        guard origin != to else { return try remove(id) }
        let json = try PercolatorJSON.encoder().encode(Row(moved: Move(from: origin, to: to)))
        try database.write { try $0.upsertAgentNote(agentID: id.description, sessionID: session.description, json: json) }
    }

    /// Removes the agent's note (idempotent): sent, or its conversation was cleared.
    func remove(_ id: AgentID) throws {
        try database.write { try $0.deleteAgentNote(agentID: id.description) }
    }

    /// A one-line `/name …` prompt: a slash command, which a leading note would turn into plain text (provider-neutral).
    static func isCommand(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") && !trimmed.contains(where: \.isNewline)
    }

    /// What the next prompt carries ahead of the person's text (`TurnRequest.preamble`).
    static func preamble(for move: Move) -> String {
        "<percolator-note>This session moved from \(move.from) to \(move.to); files under \(move.from) are no longer yours: "
            + "use \(move.to).</percolator-note>\n\n"
    }
}
