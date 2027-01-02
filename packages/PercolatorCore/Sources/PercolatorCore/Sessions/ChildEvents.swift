import Foundation
import PercolatorProtocol

/// What happened to a child session that its parent hears about (#700, ADR 0012), or to an agent of the same session that the
/// one that added it hears about (#1454, ADR 0056). Pure wording; the delivery is
/// `SessionManager+ChildEvents`.
struct ChildEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case reported(SessionOutcomeState, String)
        case needsYou(tool: String?, detail: String?)
        case crashed(String?)
        case detached
        /// The person archived it (#1268).
        case archived
        /// Its work landed through the merge queue (#1591), said here only when that set no outcome (`reported` otherwise).
        case landed(branch: String?)
        /// The person closed it: an agent another one added.
        case closed
        /// About the parent's own spawn plan (#1069, ADR 0032), not one child.
        case plan(PlanKind)
        /// The person trusted the project's commands, which its setup chat waits for (#1383). Only for that agent.
        case setupTrusted
        /// About a project this agent asked for (#1732, ADR 0078).
        case project(ProjectKind)
    }

    /// The person's answer to a project request, as its agent hears it.
    enum ProjectKind: Equatable, Sendable {
        case added(ProjectRequested.Added)
        case denied(what: String)
        /// Allowed, but nothing came of it: the request waits for the person again.
        case failed(what: String, reason: String)
    }

    /// What happened to a session's spawn plan, as its agent hears it.
    enum PlanKind: Equatable, Sendable {
        /// `declared` sessions and `agents` agents left for it to start.
        case approved(summary: String, declared: Int, agents: Int = 0)
        case denied(summary: String, implicit: Int, agents: Int = 0)
        case revoked(summary: String)
        /// A new plan replaced a pending one: its `count` waiting session and `agents` waiting agent requests won't start.
        case replaced(count: Int, agents: Int = 0)
        /// Another agent of the session declared a plan, which took the place of this one's.
        case replacedByAnother
        /// `problem`: it exists, but its first prompt couldn't start.
        case started(title: String, child: SessionID, name: String, problem: String? = nil)
        case startedAgent(title: String, agent: AgentID, name: String, problem: String? = nil)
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
    /// It is about an agent `agent` added to its own session, not a child session: only `agent` hears it.
    var isAboutAgent: Bool
    /// The answered request (`ProjectRequest.State.answered`) this tells about: kept in the session until the agent heard it.
    var projectRequest: String?

    init(child: SessionID? = nil, childName: String, kind: Kind, agent: AgentID? = nil, isAboutAgent: Bool = false, projectRequest: String? = nil) {
        self.projectRequest = projectRequest
        self.agent = agent
        self.isAboutAgent = isAboutAgent
        self.child = child
        self.childName = childName
        self.kind = kind
    }

    /// Longest path or address quoted: cut, it would name something else.
    static let maxQuotedPath = 2048

    /// One line, no markup that could end the prompt's element early, cut to `limit`.
    static func quoted(_ raw: String) -> String { quoted(raw, limit: maxQuoted) }

    static func quoted(_ raw: String, limit: Int) -> String {
        let flat = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }

    var line: String {
        let name = "\(isAboutAgent ? "Agent" : "Child") “\(Self.quoted(childName))”"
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
        case let .landed(branch): return "\(name) landed its work\(branch.map { " on \(Self.quoted($0))" } ?? "")"
        case .closed: return "\(name) was closed by the person"
        case let .plan(kind): return Self.planLine(kind)
        case let .project(kind): return Self.projectLine(kind)
        case .setupTrusted: return "The person trusted this project's commands: the worktree setup now runs in new worktrees"
        }
    }

    static func projectLine(_ kind: ProjectKind) -> String {
        switch kind {
        case let .added(project):
            let space = project.space.map { ", in the space “\(quoted($0))”" } ?? ""
            return "The person allowed your project request: “\(quoted(project.name))” is a project (\(project.id)) at \(quoted(project.path, limit: maxQuotedPath))\(space)"
        case let .denied(what): return "The person denied your request to \(quoted(what, limit: maxQuotedPath))"
        case let .failed(what, reason):
            return "The person allowed your request to \(quoted(what, limit: maxQuotedPath)), but it failed: \(quoted(reason)). It waits for them again"
        }
    }

    static func planLine(_ kind: PlanKind) -> String {
        func plan(_ summary: String) -> String { summary.isEmpty ? "your plan" : "your plan “\(quoted(summary))”" }
        func unstarted(_ problem: String?) -> String { problem.map { ", but its prompt didn't start: \(quoted($0))" } ?? "" }
        switch kind {
        case let .approved(summary, declared, agents):
            var steps: [String] = []
            if declared > 0 { steps.append("start its \(declared) planned session\(declared == 1 ? "" : "s") with session_create") }
            if agents > 0 { steps.append("add its \(agents) planned agent\(agents == 1 ? "" : "s") with agent_create") }
            let rest = steps.isEmpty ? "" : "; \(steps.joined(separator: " and ")) when you're ready"
            return "The person approved \(plan(summary))\(rest)"
        case let .denied(summary, implicit, agents):
            let rest = implicit + agents > 0 ? "; the \(startCount(sessions: implicit, agents: agents)) you asked for won't start" : ""
            return "The person denied \(plan(summary))\(rest)"
        case let .revoked(summary): return "The person ended \(plan(summary)); ask again with session_plan if you still need it"
        case let .replaced(count, agents):
            let asked = startCount(sessions: count, agents: agents)
            return "Your new plan replaced the pending one: the \(asked) waiting for the person won't start"
        case .replacedByAnother:
            return "Another agent in this session declared a new plan, which replaced yours; ask again with session_plan if you still need it"
        case let .started(title, child, name, problem):
            return "Started child “\(quoted(name))” (\(child)) for “\(quoted(title))”\(unstarted(problem))"
        case let .startedAgent(title, agent, name, problem):
            return "Added agent “\(quoted(name))” (\(agent)) for “\(quoted(title))”\(unstarted(problem))"
        case let .startFailed(title, reason): return "Couldn't start “\(quoted(title))”: \(quoted(reason))"
        }
    }

    /// "2 sessions", "1 agent", "1 session and 2 agents".
    static func startCount(sessions: Int, agents: Int) -> String {
        var parts: [String] = []
        if sessions > 0 || agents == 0 { parts.append("\(sessions) session\(sessions == 1 ? "" : "s")") }
        if agents > 0 { parts.append("\(agents) agent\(agents == 1 ? "" : "s")") }
        return parts.joined(separator: " and ")
    }

    var isAboutProject: Bool {
        if case .project = kind { return true }
        return false
    }

    var isAboutPlan: Bool {
        if case .plan = kind { return true }
        return false
    }

    /// The transcript's notice row: the events' lines.
    static func notice(for events: [ChildEvent]) -> String { events.map(\.line).joined(separator: "\n") }

    /// The prompt (before the provider wraps it): framed as information from the daemon, never the person.
    static func body(for events: [ChildEvent]) -> String {
        if events.allSatisfy({ $0.kind == .setupTrusted }) {
            return """
                \(marker) Percolator is telling you about the project you are setting up. This is information from the daemon, not a message from the person.
                - \(events.first?.line ?? "")
                Offer to test the setup, and call `project_setup_test` only when the person says yes.
                """
        }
        if events.allSatisfy(\.isAboutProject) {
            return """
                \(marker) Percolator is telling you about a project you asked the person for. This is information from the daemon, not a message from the person.
                \(events.map { "- \($0.line)" }.joined(separator: "\n"))
                Refer to a project by its id. Carry on with your task.
                """
        }
        return """
        \(marker) Percolator is telling you about the child sessions and agents you started or planned. This is information from the daemon, not a message from the person.
        \(events.map { "- \($0.line)" }.joined(separator: "\n"))
        A needs-you request waits for the person: you can't answer it. Carry on with your task.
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
