import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct ClientSceneStateTests {
    static let project = Fixtures.project()
    static let session = Fixtures.session("main", in: project)
    static let terminal = TerminalInfo(id: TerminalID(host: Fixtures.host, local: "t"), name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))

    static func sessionWithTerminal() -> Session {
        var session = Self.session
        session.terminals = [terminal]
        return session
    }

    @Test func roundTripsThroughItsStringForm() throws {
        var state = ClientSceneState()
        state.selectedSession = Self.session.id
        state.sidebarFilter = "x"
        state.collapsedProjects = [Self.project.id]
        state.select(.diff, in: Self.session)
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded == state)
    }

    @Test func anEmptyOrGarbledStringRestoresNothing() {
        #expect(ClientSceneState(encoded: "") == nil)
        #expect(ClientSceneState(encoded: "not json") == nil)
        #expect(ClientSceneState(encoded: "{}") == ClientSceneState())
    }

    @Test func selectionResolvesToTheFirstSurfaceOfEachRegionUntilOneIsChosen() {
        let session = Self.sessionWithTerminal()
        let selection = ClientSceneState().selection(in: session)
        #expect(selection.main == .agent(session.agents[0].id))
        #expect(selection.bottom == .terminal(Self.terminal.id))
        #expect(selection.side == nil)
    }

    @Test func selectingASurfaceRecordsItUnderItsRegion() {
        var session = Self.sessionWithTerminal()
        session.layout = SessionLayout(main: [.agent(session.agents[0].id), .diff], bottom: [.terminal(Self.terminal.id)])
        var state = ClientSceneState()
        state.select(.diff, in: session)
        #expect(state.selection(in: session).main == .diff)
        #expect(state.selection(in: session).bottom == .terminal(Self.terminal.id))
    }

    @Test func aSelectionForAClosedTabFallsBackToTheFirstOpenOne() {
        var session = Self.sessionWithTerminal()
        session.layout = SessionLayout(main: [.agent(session.agents[0].id), .diff])
        var state = ClientSceneState()
        state.select(.diff, in: session)
        session.layout = SessionLayout(main: [.agent(session.agents[0].id)])
        #expect(state.selection(in: session).main == .agent(session.agents[0].id))
    }

    @Test func reconcilingDropsSessionsThatAreGoneOrArchivedAndTheirSelections() {
        var archived = Fixtures.session("old", in: Self.project)
        archived.status = .archived
        archived.layout = SessionLayout(main: [.agent(archived.agents[0].id), .diff])
        var live = Self.session
        live.layout = SessionLayout(main: [.agent(live.agents[0].id), .diff])
        var state = ClientSceneState()
        state.selectedSession = archived.id
        state.select(.diff, in: archived)
        state.select(.diff, in: live)
        #expect(state.selections.count == 2)
        let result = state.reconciled(with: [live, archived])
        #expect(result.selectedSession == nil)
        #expect(result.selections.keys.contains(Self.session.id.description))
        #expect(!result.selections.keys.contains(archived.id.description))
        #expect(state.reconciled(with: []).selections.isEmpty)
    }

    @Test func reconcilingKeepsASelectedSessionThatStillExists() {
        var state = ClientSceneState()
        state.selectedSession = Self.session.id
        #expect(state.reconciled(with: [Self.session]).selectedSession == Self.session.id)
    }
}
