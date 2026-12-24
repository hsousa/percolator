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

    /// What waits for the agent's next prompt: a move, the briefing of an agent that joined others (#1454), or both.
    struct Note: Codable, Hashable, Sendable {
        var moved: Move?
        var briefing: String?

        var isEmpty: Bool { moved == nil && briefing == nil }
    }

    /// The agent's note, nil when none (or the row can't be read).
    func note(of id: AgentID) -> Note? {
        guard let data = try? database.read({ try $0.agentNote(agentID: id.description) }), data.count <= Self.maxReadBytes,
              var note = try? PercolatorJSON.decoder().decode(Note.self, from: data) else { return nil }
        if let move = note.moved, move.from.isEmpty || move.to.isEmpty || move.from == move.to { note.moved = nil }
        if note.briefing?.isEmpty == true { note.briefing = nil }
        return note.isEmpty ? nil : note
    }

    /// The agent's pending move.
    func move(of id: AgentID) -> Move? { note(of: id)?.moved }

    /// Arms the note for a move from `from` to `to`. A note not yet sent keeps its own `from` (the conversation only knows the
    /// first folder); a move back there drops it. A briefing waiting with it stays.
    func noteMove(of id: AgentID, from: String, to: String) throws {
        var note = note(of: id) ?? Note()
        let origin = note.moved?.from ?? from
        note.moved = origin == to ? nil : Move(from: origin, to: to)
        try store(note, of: id)
    }

    /// Arms the briefing of an agent that joins others in its session.
    func noteBriefing(of id: AgentID, _ text: String) throws {
        var note = note(of: id) ?? Note()
        note.briefing = text
        try store(note, of: id)
    }

    /// Arms `sent` again (its prompt was refused), beside what was armed meanwhile.
    func restore(_ sent: Note, of id: AgentID) throws {
        if let briefing = sent.briefing { try noteBriefing(of: id, briefing) }
        if let move = sent.moved { try noteMove(of: id, from: move.from, to: move.to) }
    }

    private func store(_ note: Note, of id: AgentID) throws {
        guard !note.isEmpty else { return try remove(id) }
        let json = try PercolatorJSON.encoder().encode(note)
        try database.write { try $0.upsertAgentNote(agentID: id.description, sessionID: session.description, json: json) }
    }

    /// Removes the agent's note (idempotent): sent, or its conversation was cleared.
    func remove(_ id: AgentID) throws {
        try database.write { try $0.deleteAgentNote(agentID: id.description) }
    }

    /// A one-line `/name …` prompt: a slash command, which a leading note would turn into plain text (provider-neutral). The
    /// completion request the daemon appends to a started agent's prompt doesn't count.
    static func isCommand(_ text: String) -> Bool {
        let own = text.range(of: SessionManager.completionLead).map { text[..<$0.lowerBound] } ?? text[...]
        let trimmed = own.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") && !trimmed.contains(where: \.isNewline)
    }

    /// What the next prompt carries ahead of the person's text (`TurnRequest.preamble`).
    static func preamble(for note: Note) -> String {
        let move = note.moved.map {
            "This session moved from \($0.from) to \($0.to); files under \($0.from) are no longer yours: use \($0.to)."
        }
        return [note.briefing, move].compactMap(\.self).map { "<percolator-note>\($0)</percolator-note>\n\n" }.joined()
    }
}
