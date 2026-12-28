import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TabCloseConfirmationTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let shell = TerminalID(host: host, local: "shell")

    static func session(status: SessionStatus = .idle) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n",
            workspace: .root, status: status,
            agents: [Agent(id: agent, conversationID: "c", previousConversationIDs: [])],
            terminals: [
                TerminalInfo(id: shell, name: "zsh", command: nil, cwd: "/", createdAt: created),
            ],
            createdAt: created, lastActivityAt: created
        )
    }

    /// ADR 0056: closing the tab closes the agent, so only one that would lose work asks.
    @Test func onlyAWorkingAgentAsks() throws {
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session()) == nil)
        for turn in [AgentTurnState.running, .waiting] {
            var session = Self.session(status: .running)
            session.agents[0].turn = turn
            #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: session)?.surface == .agent(Self.agent))
        }
        var tasks = Self.session()
        tasks.agents[0].runningTasks = 1
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: tasks) != nil, "background tasks are work")
    }

    @Test func aWorkingSiblingIsNoReasonToAsk() {
        var session = Self.session(status: .running)
        session.agents.append(Agent(id: AgentID(host: Self.host, local: "b"), conversationID: nil, previousConversationIDs: [], turn: .running))
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: session) == nil)
    }

    @Test func otherTabsAndAgentsNoLongerOpenCloseAtOnce() {
        var session = Self.session(status: .running)
        session.agents[0].turn = .running
        for surface in [Surface.terminal(Self.shell), .diff, .settings, .tasks(Self.agent), .unknown(kind: "x", id: nil),
                        .agent(AgentID(host: Self.host, local: "gone"))] {
            #expect(TabCloseConfirmation(closing: surface, in: session) == nil)
        }
    }

    /// #1646: unsent notes go with their tab.
    @Test func aBrowserTabAsksOnlyWithUnsentNotes() throws {
        let tab = BrowserTabID(host: Self.host, local: "b")
        var session = Self.session()
        session.browserTabs = [BrowserTab(id: tab, url: "https://a.test/", title: "Shop")]
        #expect(TabCloseConfirmation(closing: .browser(tab), in: session) == nil)
        session.browserTabs?[0].noteCount = 0
        #expect(TabCloseConfirmation(closing: .browser(tab), in: session) == nil)
        session.browserTabs?[0].noteCount = 1
        let one = try #require(TabCloseConfirmation(closing: .browser(tab), in: session))
        #expect(one.title == "Close “Shop”?" && one.confirmLabel == "Delete Notes and Close")
        #expect(one.message.contains("a note"))
        session.browserTabs?[0].noteCount = 3
        #expect(TabCloseConfirmation(closing: .browser(tab), in: session)?.message.contains("3 notes") == true)
    }

    /// #1648
    @Test func aSimulatorTabAsksOnlyWithUnsentNotes() throws {
        let tab = SimulatorTabID(host: Self.host, local: "d")
        var session = Self.session()
        session.simulatorTabs = [SimulatorTab(id: tab, udid: "u")]
        #expect(TabCloseConfirmation(closing: .simulator(tab), in: session) == nil)
        session.simulatorTabs?[0].noteCount = 1
        let one = try #require(TabCloseConfirmation(closing: .simulator(tab), in: session))
        #expect(one.title == "Close “Simulator”?" && one.confirmLabel == "Delete Notes and Close")
    }

    @Test func itSaysWhatStopsAndNamesTheAgentAmongOthers() {
        var session = Self.session()
        let alone = TabCloseConfirmation(stopping: Self.agent, in: session)
        #expect(alone.title == "Close the agent?" && alone.confirmLabel == "Stop and Close")
        #expect(alone.message.contains("stops its turn and its background tasks"))
        session.agents[0].title = "Fix login"
        session.agents.append(Agent(id: AgentID(host: Self.host, local: "b"), conversationID: nil, previousConversationIDs: []))
        #expect(TabCloseConfirmation(stopping: Self.agent, in: session).title == "Close “Fix login”?")
    }
}
