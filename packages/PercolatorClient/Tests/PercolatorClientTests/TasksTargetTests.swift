import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

/// The agent the Tasks entries act on and whether they're offered (both apps: the Mac's toolbar, Session menu and palette,
/// iOS's chip and palette, #926).
@Suite(.timeLimit(.minutes(1))) struct TasksTargetTests {
    static let host = HostID(rawValue: "h")
    static let first = AgentID(host: host, local: "a1")
    static let second = AgentID(host: host, local: "a2")
    static let codex = ProviderID("codex")

    static func session(_ agents: [AgentID]) -> Session {
        var session = Fixtures.session("main", in: Fixtures.project())
        session.agents = agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) }
        return session
    }

    static func tasksAgent(_ agents: [AgentID], _ selection: SurfaceSelection) -> AgentID? {
        session(agents).tasksAgent(selection: selection)
    }

    @Test func theSelectedAgentTabWinsElseTheDefaultAgent() {
        let agents = [Self.first, Self.second]
        #expect(Self.tasksAgent(agents, SurfaceSelection(main: .agent(Self.second))) == Self.second)
        #expect(Self.tasksAgent(agents, SurfaceSelection(main: .diff)) == Self.first)
        #expect(Self.tasksAgent(agents, SurfaceSelection(main: .tasks(Self.second))) == Self.second)
        // A selection that names an agent the session doesn't have falls back to the default one.
        #expect(Self.tasksAgent(agents, SurfaceSelection(main: .agent(AgentID(host: Self.host, local: "gone")))) == Self.first)
        #expect(Self.tasksAgent([], SurfaceSelection()) == nil)
        var prompted = Self.session(agents)
        prompted.agents[1].promptedAt = Date(timeIntervalSince1970: 1)
        #expect(prompted.tasksAgent(selection: SurfaceSelection(main: .diff)) == Self.second, "the one last prompted")
    }

    /// iOS's compact column shows the focused tab first: a focused agent (or its Tasks tab) wins over main's selection.
    @Test func aFocusedAgentOrTasksTabWinsOverTheMainSelection() {
        let session = Self.session([Self.first, Self.second])
        let main = SurfaceSelection(main: .agent(Self.first))
        #expect(session.tasksAgent(selection: main, focus: .agent(Self.second)) == Self.second)
        #expect(session.tasksAgent(selection: main, focus: .tasks(Self.second)) == Self.second)
        // A focus elsewhere, or on an agent the session doesn't have, leaves main's rule.
        #expect(session.tasksAgent(selection: main, focus: .diff) == Self.first)
        #expect(session.tasksAgent(selection: main, focus: .agent(AgentID(host: Self.host, local: "gone"))) == Self.first)
    }

    /// Offered while the agent's provider has background tasks, or isn't reported yet (no flash of a missing entry).
    @Test func offeredUnlessTheReportedProviderLacksBackgroundTasks() {
        let without = ProviderInfo(id: Self.codex, displayName: "Codex", available: true, backgroundTasks: false)
        let with = ProviderInfo(id: Self.codex, displayName: "Codex", available: true, backgroundTasks: true)
        #expect(TasksGating.isOffered(provider: nil) { _ in without })
        #expect(TasksGating.isOffered(provider: Self.codex) { _ in with })
        #expect(!TasksGating.isOffered(provider: Self.codex) { _ in without })
        // Claude reported without its info yet: the built-in Claude's (background tasks).
        #expect(TasksGating.isOffered(provider: .claude) { _ in nil })
    }
}
