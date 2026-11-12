import Darwin
import Foundation
import PercolatorProtocol

/// Where a person approval came from, as its prompt says (#500). Display only, never a trust input: the asker can't pick
/// its pid (the kernel's, read at accept), but placing it is best effort (double-forked daemons, tmux, a pid racing exit).
enum PersonOrigin {
    /// Nothing better is known: the peer's pid is gone, reused, or unreadable.
    static let unknownLocal = "from a program on this Mac, outside the Percolator app"

    /// A process outside every session: its executable's name and controlling terminal (`ttys003`), if any.
    struct Program: Equatable, Sendable {
        var name: String
        var tty: String?
    }

    enum Place: Equatable, Sendable {
        case terminal(TerminalID, session: SessionID)
        case agent(AgentID, session: SessionID)
        case program(Program)
        case unknown

        var terminal: TerminalID? {
            if case .terminal(let id, _) = self { return id }
            return nil
        }

        var session: SessionID? {
            switch self {
            case .terminal(_, let session), .agent(_, let session): session
            case .program, .unknown: nil
            }
        }
    }

    /// Places `pid` in the session root owning it (`SessionRootOwners`), else names it by `program`.
    static func place(of pid: Int32, tree: ProcessTree, roots: [SessionID: [SessionRoot]], program: (Int32) -> Program?) -> Place {
        if let match = SessionRootOwners(roots).match(pid, in: tree) {
            switch match.source {
            case .terminal(let id): return .terminal(id, session: match.session)
            case .agent(let id): return .agent(id, session: match.session)
            }
        }
        return program(pid).map(Place.program) ?? .unknown
    }

    /// The prompt's words for `place`; `session` is the stored session it names (nil: gone). Session, tab and program
    /// names are chosen by clients or the asker, so only `PersonOnly.quoted`.
    static func text(_ place: Place, session: Session?) -> String {
        let sessionName = PersonOnly.quoted(session?.name ?? "", or: "a session")
        switch place {
        case .terminal(let id, _):
            let tab = PersonOnly.quoted(session?.terminals.first { $0.id == id }?.name ?? "", or: "a terminal")
            return "from the shell in \(sessionName) ▸ \(tab)"
        case .agent:
            return "from a program an agent ran in \(sessionName)"
        case .program(let program):
            let name = PersonOnly.quoted(program.name, or: "a program")
            let tty = DeviceName.cleaned(program.tty ?? "")
            return "from \(name) on \(tty.isEmpty ? "this Mac" : tty), outside Percolator"
        case .unknown:
            return unknownLocal
        }
    }
}
