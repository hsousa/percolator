import Foundation
import PercolatorProtocol

/// What happened to a child session that its parent hears about (#700, ADR 0012). Pure wording; the delivery is
/// `SessionManager+ChildEvents`.
struct ChildEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case reported(SessionOutcomeState, String)
        case needsYou(tool: String?, detail: String?)
        case crashed(String?)
        case detached
        /// The person archived it (#1268).
        case archived
        /// About the parent's own spawn plan (#1069, ADR 0032), not one child.
        case plan(PlanKind)
    }

    /// What happened to a session's spawn plan, as its agent hears it.
    enum PlanKind: Equatable, Sendable {
        case approved(summary: String, declared: Int)
        case denied(summary: String, implicit: Int)
        case revoked(summary: String)
        /// A new plan replaced a pending one: its `count` waiting session requests won't start.
        case replaced(count: Int)
        /// Another agent of the session declared a plan, which took the place of this one's.
        case replacedByAnother
        case started(title: String, child: SessionID, name: String)
        case startFailed(title: String, reason: String)
    }

    /// First thing inside the prompt's element: how a rebuilt transcript tells a child event from other injected context.
    static let marker = "[percolator-child-event]"
    /// Longest words quoted from a child (names, summaries, requests, exit messages).
    static let maxQuoted = 200

    var child: SessionID?
    var childName: String
    var kind: Kind
    /// The agent it is for (the child's starter, the plan's declarer); nil, or one that closed = the session's default agent.
    var agent: AgentID?

    init(child: SessionID? = nil, childName: String, kind: Kind, agent: AgentID? = nil) {
        self.agent = agent
        self.child = child
        self.childName = childName
        self.kind = kind
    }

    /// One line, no markup that could end the prompt's element early, cut to `maxQuoted`.
    static func quoted(_ raw: String) -> String {
        let flat = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
        return flat.count > maxQuoted ? String(flat.prefix(maxQuoted - 1)) + "…" : flat
    }

    var line: String {
        let name = "Child “\(Self.quoted(childName))”"
        switch kind {
        case let .reported(state, summary): return "\(name) reported \(state.rawValue): \(Self.quoted(summary))"
        case let .needsYou(tool, detail):
            let what = [tool, detail].compactMap { $0 }.map(Self.quoted).filter { !$0.isEmpty }.joined(separator: ": ")
            return what.isEmpty ? "\(name) needs you" : "\(name) needs you: \(what)"
        case let .crashed(message):
            let why = message.map(Self.quoted) ?? ""
            return why.isEmpty ? "\(name) crashed" : "\(name) crashed: \(why)"
        case .detached: return "\(name) was detached by you"
        case .archived: return "\(name) was archived"
        case let .plan(kind): return Self.planLine(kind)
        }
    }

    static func planLine(_ kind: PlanKind) -> String {
        func plan(_ summary: String) -> String { summary.isEmpty ? "your plan" : "your plan “\(quoted(summary))”" }
        switch kind {
        case let .approved(summary, declared):
            let rest = declared > 0 ? "; start its \(declared) planned session\(declared == 1 ? "" : "s") with session_create when you're ready" : ""
            return "The person approved \(plan(summary))\(rest)"
        case let .denied(summary, implicit):
            let rest = implicit > 0 ? "; the \(implicit) session\(implicit == 1 ? "" : "s") you asked for won't start" : ""
            return "The person denied \(plan(summary))\(rest)"
        case let .revoked(summary): return "The person ended \(plan(summary)); ask again with session_plan if you still need sessions"
        case let .replaced(count):
            return "Your new plan replaced the pending one: \(count) session request\(count == 1 ? "" : "s") waiting for the person won't start"
        case .replacedByAnother:
            return "Another agent in this session declared a new plan, which replaced yours; ask again with session_plan if you still need sessions"
        case let .started(title, child, name):
            return "Started child “\(quoted(name))” (\(child)) for “\(quoted(title))”"
        case let .startFailed(title, reason): return "Couldn't start “\(quoted(title))”: \(quoted(reason))"
        }
    }

    var isAboutPlan: Bool {
        if case .plan = kind { return true }
        return false
    }

    /// The transcript's notice row: the events' lines.
    static func notice(for events: [ChildEvent]) -> String { events.map(\.line).joined(separator: "\n") }

    /// The prompt (before the provider wraps it): framed as information from the daemon, never the person.
    static func body(for events: [ChildEvent]) -> String {
        """
        \(marker) Percolator is telling you about the child sessions you started or planned. This is information from the daemon, not a message from the person.
        \(events.map { "- \($0.line)" }.joined(separator: "\n"))
        A child's needs-you request waits for the person: you can't answer it. Carry on with your task.
        """
    }

    /// Whether `injected` (a provider's unwrapped history text) is a child event's.
    static func isChildEvent(_ injected: String) -> Bool {
        injected.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(marker)
    }

    /// The notice a rebuilt transcript shows for `injected` (a child event's text): its bullet lines.
    static func noticeText(fromBody injected: String) -> String {
        let lines = injected.split(separator: "\n").filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) }
        return lines.isEmpty ? "A child session event" : lines.joined(separator: "\n")
    }
}

/// What an agent's own status told the daemon about its session, for its parent (#700).
enum ChildSignal: Sendable {
    case needsYou(PendingRequestSummary)
    case crashed(AgentExit)
}
