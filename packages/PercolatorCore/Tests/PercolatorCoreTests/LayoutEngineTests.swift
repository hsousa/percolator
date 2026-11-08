import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct LayoutEngineTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let t1 = TerminalID(host: host, local: "t1")
    static let t2 = TerminalID(host: host, local: "t2")
    static let ghost = TerminalID(host: host, local: "ghost")

    static func session() -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root, status: .idle,
            agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
            terminals: [t1, t2].map { TerminalInfo(id: $0, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0)) },
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    static func layout() -> SessionLayout { SessionLayout.default(for: session()) }

    private func code(_ op: LayoutOp, on layout: SessionLayout = LayoutEngineTests.layout()) -> ProtocolError.Code? {
        do { _ = try LayoutEngine.apply(op, to: layout, in: Self.session()); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    @Test func aTasksTabOpensForAnExistingAgentOnly() throws {
        let session = Self.session()
        let layout = try LayoutEngine.apply(.openTab(.tasks(Self.agent), in: .main, at: nil), to: SessionLayout(), in: session)
        #expect(layout.main == [.tasks(Self.agent)])
        let missing = AgentID(host: Self.host, local: "nope")
        #expect(throws: ProtocolError.self) { try LayoutEngine.apply(.openTab(.tasks(missing), in: .main, at: nil), to: SessionLayout(), in: session) }
        #expect(try LayoutEngine.apply(.closeTab(.tasks(Self.agent)), to: layout, in: session).main.isEmpty)
    }

    @Test func opensADiffTabAtTheEndOfMain() throws {
        let result = try LayoutEngine.apply(.openTab(.diff, in: .main, at: nil), to: Self.layout(), in: Self.session())
        #expect(result.main == [.agent(Self.agent), .diff])
    }

    @Test func opensATabAtAnIndexClampedToTheList() throws {
        let first = try LayoutEngine.apply(.openTab(.diff, in: .main, at: 0), to: Self.layout(), in: Self.session())
        #expect(first.main == [.diff, .agent(Self.agent)])
        let last = try LayoutEngine.apply(.openTab(.diff, in: .main, at: 99), to: Self.layout(), in: Self.session())
        #expect(last.main == [.agent(Self.agent), .diff])
        let negative = try LayoutEngine.apply(.openTab(.diff, in: .main, at: -3), to: Self.layout(), in: Self.session())
        #expect(negative.main == [.diff, .agent(Self.agent)])
    }

    @Test func openingAnOpenTabMovesItInsteadOfDuplicatingIt() throws {
        let result = try LayoutEngine.apply(.openTab(.terminal(Self.t1), in: .side, at: nil), to: Self.layout(), in: Self.session())
        #expect(result.side == [.terminal(Self.t1)])
        #expect(result.bottom == [.terminal(Self.t2)])
    }

    @Test func refusesToOpenASurfaceTheSessionDoesNotHave() {
        #expect(code(.openTab(.terminal(Self.ghost), in: .bottom, at: nil)) == .notFound)
        #expect(code(.openTab(.agent(AgentID(host: Self.host, local: "ghost")), in: .main, at: nil)) == .notFound)
        #expect(code(.openTab(.unknown(kind: "simulator", id: nil), in: .side, at: nil)) == .invalidRequest)
    }

    @Test func closingATabRemovesItAndIsANoOpWhenAbsent() throws {
        let closed = try LayoutEngine.apply(.closeTab(.terminal(Self.t1)), to: Self.layout(), in: Self.session())
        #expect(closed.bottom == [.terminal(Self.t2)])
        #expect(try LayoutEngine.apply(.closeTab(.diff), to: Self.layout(), in: Self.session()) == Self.layout())
    }

    @Test func theMainAgentTabCannotBeClosedButOtherAgentTabsCan() throws {
        #expect(code(.closeTab(.agent(Self.agent))) == .invalidRequest)
        var session = Self.session()
        let extra = AgentID(host: Self.host, local: "extra")
        session.agents.append(Agent(id: extra, conversationID: nil, previousConversationIDs: []))
        let opened = try LayoutEngine.apply(.openTab(.agent(extra), in: .main, at: nil), to: Self.layout(), in: session)
        let closed = try LayoutEngine.apply(.closeTab(.agent(extra)), to: opened, in: session)
        #expect(closed.main == [.agent(Self.agent)])
    }

    // MARK: The home's pinned Home tab

    static func homeLayout() -> SessionLayout { SessionLayout.default(for: session(), isHome: true) }

    private func homeCode(_ op: LayoutOp, on layout: SessionLayout = LayoutEngineTests.homeLayout()) -> ProtocolError.Code? {
        do { _ = try LayoutEngine.apply(op, to: layout, in: Self.session(), isHome: true); return nil } catch let error as ProtocolError {
            return error.code
        } catch { return .internalError }
    }

    @Test func theHomesHomeTabCannotBeClosedOrMovedAway() {
        #expect(homeCode(.closeTab(.home)) == .invalidRequest)
        #expect(homeCode(.moveTab(.home, to: .side, at: nil)) == .invalidRequest)
        #expect(homeCode(.moveTab(.home, to: .main, at: 1)) == .invalidRequest)
        #expect(homeCode(.openTab(.home, in: .bottom, at: nil)) == .invalidRequest)
        #expect(homeCode(.openTab(.home, in: .main, at: 1)) == .invalidRequest)
        // Where it already is: a no-op.
        #expect(homeCode(.moveTab(.home, to: .main, at: 0)) == nil)
        #expect(homeCode(.openTab(.home, in: .main, at: 0)) == nil)
    }

    @Test func theHomesHomeTabRefusalSaysWhy() {
        do {
            _ = try LayoutEngine.apply(.closeTab(.home), to: Self.homeLayout(), in: Self.session(), isHome: true)
            Issue.record("closing Home was accepted")
        } catch let error as ProtocolError {
            #expect(error.message.contains("Home tab"))
        } catch { Issue.record("\(error)") }
    }

    @Test func tabsOpenedOrMovedBeforeTheHomeTabLandAfterIt() throws {
        let opened = try LayoutEngine.apply(.openTab(.diff, in: .main, at: 0), to: Self.homeLayout(), in: Self.session(), isHome: true)
        #expect(opened.main == [.home, .diff, .agent(Self.agent)])
        let moved = try LayoutEngine.apply(.moveTab(.agent(Self.agent), to: .main, at: -3), to: opened, in: Self.session(), isHome: true)
        #expect(moved.main == [.home, .agent(Self.agent), .diff])
        let fromBottom = try LayoutEngine.apply(.moveTab(.terminal(Self.t2), to: .main, at: 0), to: Self.homeLayout(), in: Self.session(), isHome: true)
        #expect(fromBottom.main.first == .home)
    }

    @Test func aStoredHomeLayoutWithoutTheHomeTabReopensItFirst() throws {
        let reopened = try LayoutEngine.apply(.openTab(.home, in: .main, at: 0), to: Self.layout(), in: Self.session(), isHome: true)
        #expect(reopened.main == [.home, .agent(Self.agent)])
        // Until it is back, other tabs move freely.
        let moved = try LayoutEngine.apply(.openTab(.diff, in: .main, at: 0), to: Self.layout(), in: Self.session(), isHome: true)
        #expect(moved.main == [.diff, .agent(Self.agent)])
    }

    @Test func anotherSessionsHomeTabIsAnOrdinaryTab() throws {
        let layout = SessionLayout(main: [.home, .agent(Self.agent)])
        let closed = try LayoutEngine.apply(.closeTab(.home), to: layout, in: Self.session())
        #expect(closed.main == [.agent(Self.agent)])
        let moved = try LayoutEngine.apply(.openTab(.diff, in: .main, at: 0), to: layout, in: Self.session())
        #expect(moved.main == [.diff, .home, .agent(Self.agent)])
    }

    @Test func movingATabNeedsItToBeOpen() throws {
        let moved = try LayoutEngine.apply(.moveTab(.terminal(Self.t2), to: .bottom, at: 0), to: Self.layout(), in: Self.session())
        #expect(moved.bottom == [.terminal(Self.t2), .terminal(Self.t1)])
        #expect(code(.moveTab(.diff, to: .side, at: nil)) == .notFound)
    }

    @Test func movingATabClampsItsIndexToTheTargetList() throws {
        let end = try LayoutEngine.apply(.moveTab(.terminal(Self.t1), to: .main, at: 99), to: Self.layout(), in: Self.session())
        #expect(end.main == [.agent(Self.agent), .terminal(Self.t1)])
        #expect(end.bottom == [.terminal(Self.t2)])
        let start = try LayoutEngine.apply(.moveTab(.terminal(Self.t1), to: .main, at: -5), to: Self.layout(), in: Self.session())
        #expect(start.main == [.terminal(Self.t1), .agent(Self.agent)])
        let within = try LayoutEngine.apply(.moveTab(.terminal(Self.t1), to: .bottom, at: 99), to: Self.layout(), in: Self.session())
        #expect(within.bottom == [.terminal(Self.t2), .terminal(Self.t1)])
    }

    @Test func fractionsAreClampedAndMainHasNone() throws {
        let low = try LayoutEngine.apply(.setFraction(.bottom, 0.0), to: Self.layout(), in: Self.session())
        #expect(low.bottomFraction == SessionLayout.fractionRange.lowerBound)
        let high = try LayoutEngine.apply(.setFraction(.side, 5), to: Self.layout(), in: Self.session())
        #expect(high.sideFraction == SessionLayout.fractionRange.upperBound)
        #expect(code(.setFraction(.main, 0.5)) == .invalidRequest)
        #expect(code(.setFraction(.bottom, .nan)) == .invalidRequest)
    }

    @Test func collapsingTogglesTheFlagAndMainCannotCollapse() throws {
        let result = try LayoutEngine.apply(.setCollapsed(.side, false), to: Self.layout(), in: Self.session())
        #expect(!result.sideCollapsed)
        #expect(code(.setCollapsed(.main, true)) == .invalidRequest)
    }

    @Test func collapsingTheBottomRegionLeavesTheSideAlone() throws {
        let collapsed = try LayoutEngine.apply(.setCollapsed(.bottom, true), to: Self.layout(), in: Self.session())
        #expect(collapsed.bottomCollapsed)
        #expect(collapsed.sideCollapsed == Self.layout().sideCollapsed)
        let expanded = try LayoutEngine.apply(.setCollapsed(.bottom, false), to: collapsed, in: Self.session())
        #expect(!expanded.bottomCollapsed)
        #expect(expanded == Self.layout())
    }

    @Test func opensAFilesTabOnceAndMovesItLikeAnyTab() throws {
        let opened = try LayoutEngine.apply(.openTab(.files, in: .main, at: nil), to: Self.layout(), in: Self.session())
        #expect(opened.main == [.agent(Self.agent), .files])
        let again = try LayoutEngine.apply(.openTab(.files, in: .main, at: nil), to: opened, in: Self.session())
        #expect(again.main == [.agent(Self.agent), .files])
    }
}
