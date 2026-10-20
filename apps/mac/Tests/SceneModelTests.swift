import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite struct SceneModelTests {
    static let host = HostID(rawValue: "h")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
        workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )

    @Test func openingTheAgentInATerminalNeedsARenderedAgent() {
        var session = Self.session
        #expect(!session.canOpenAgentInTerminal)
        session.agents = [Agent(id: AgentID(host: Self.host, local: "a"), claudeSessionID: nil, previousClaudeSessionIDs: [])]
        #expect(session.canOpenAgentInTerminal)
        session.agents[0].mode = .terminal
        #expect(!session.canOpenAgentInTerminal)
    }

    @Test func restoresWhatItEncoded() {
        let model = SceneModel()
        model.state.selectedSession = Self.session.id
        model.state.sidebarFilter = "x"
        let restored = SceneModel()
        restored.restore(from: model.encoded)
        #expect(restored.state == model.state)
    }

    @Test func aGarbledStoredStateLeavesTheModelAtItsDefaults() {
        let model = SceneModel()
        model.restore(from: "not json")
        #expect(model.state == ClientSceneState())
    }

    @Test func reconcilingDropsASelectionForASessionTheDaemonNoLongerHas() {
        let model = SceneModel()
        model.state.selectedSession = Self.session.id
        model.reconcile(with: [])
        #expect(model.state.selectedSession == nil)
    }

    @Test func restoringWithTheSessionsKnownDropsAStaleSelectionRegardlessOfOrder() {
        var stale = ClientSceneState()
        stale.selectedSession = Self.session.id
        let model = SceneModel()
        model.reconcile(with: [])  // connect won the race: nothing to reconcile yet
        model.restore(from: stale.encoded(), reconcilingWith: [])
        #expect(model.state.selectedSession == nil)

        let kept = SceneModel()
        kept.restore(from: stale.encoded(), reconcilingWith: [Self.session])
        #expect(kept.state.selectedSession == Self.session.id)

        let offline = SceneModel()
        offline.restore(from: stale.encoded(), reconcilingWith: nil)
        #expect(offline.state.selectedSession == Self.session.id)
    }

    @Test func archivingTheSelectedSessionClearsTheSelection() {
        let model = SceneModel()
        model.state.selectedSession = Self.session.id
        model.didArchive(SessionID(host: Self.host, local: "other"))
        #expect(model.state.selectedSession == Self.session.id)
        model.didArchive(Self.session.id)
        #expect(model.state.selectedSession == nil)
    }

    @Test func sessionNotFoundOnlyShowsOnceConnected() {
        let id = Self.session.id
        func detail(_ connection: DaemonStore.Connection, found: Bool = false) -> SceneModel.Detail {
            SceneModel.detail(selected: id, found: found, connection: connection)
        }
        #expect(detail(.connecting) == .connecting)
        #expect(detail(.reconnecting(attempt: 2)) == .connecting)
        #expect(detail(.versionMismatch) == .connecting)
        #expect(detail(.connected(daemonVersion: "1")) == .notFound)
        #expect(detail(.connected(daemonVersion: "1"), found: true) == .session)
        #expect(SceneModel.detail(selected: nil, found: false, connection: .connecting) == .none)
    }

    @Test func errorsReadAsSentencesNotDebugDumps() {
        let text = UserMessage.text(for: ProtocolError(code: .gitFailed, message: "boom"))
        #expect(text == "Git failed. (boom)")
        #expect(!UserMessage.text(for: ClientError.connectionClosed).contains("connectionClosed"))
    }

    @Test func aDraggedFractionAppliesUntilTheDaemonAgrees() {
        #expect(SessionWorkspaceView.localFraction(drag: nil, daemon: 0.3) == nil)
        #expect(SessionWorkspaceView.localFraction(drag: 0.5, daemon: 0.3) == 0.5)
        #expect(SessionWorkspaceView.localFraction(drag: 0.5, daemon: 0.5) == nil)
        #expect(SessionWorkspaceView.localFraction(drag: 0.5, daemon: 0.5004) == nil)
    }

    @Test func cyclingMainTabsWrapsAroundBothWays() {
        let host = Self.host
        var session = Self.session
        let agent = Surface.agent(AgentID(host: host, local: "a"))
        session.layout = SessionLayout(main: [agent, .diff])
        let model = SceneModel()
        model.cycleMainTab(1, in: session)
        #expect(model.state.selection(in: session).main == .diff)
        model.cycleMainTab(1, in: session)
        #expect(model.state.selection(in: session).main == agent)
        model.cycleMainTab(-1, in: session)
        #expect(model.state.selection(in: session).main == .diff)
    }

    @Test func aTrustReviewKeepsTheStatusItWasOpenedWith() {
        let status = ProjectTrustStatus(
            projectID: Self.session.projectID, state: .untrusted, hash: "seen",
            items: [TrustItem(file: ".percolator.json", key: "k", value: "v")]
        )
        let review = SceneModel.TrustReview(status: status)
        #expect(review.id == Self.session.projectID)
        #expect(review.status.hash == "seen")
        #expect(!review.changedWhileReviewing)
        #expect(SceneModel.TrustReview(status: status, changedWhileReviewing: true).changedWhileReviewing)
    }

    // MARK: Focus per session (#119)

    static let agent = Surface.agent(AgentID(host: host, local: "a"))
    static let termID = TerminalID(host: host, local: "t")
    static let term = Surface.terminal(termID)

    /// An agent and the diff in main, a terminal in the bottom panel.
    static func workspace(_ local: String = "s", terminal: Surface = term) -> Session {
        var session = Self.session
        session.id = SessionID(host: host, local: local)
        session.layout = SessionLayout(main: [agent, .diff], bottom: [terminal])
        return session
    }

    @Test func withNoStoredFocusTheMainSelectionWantsIt() {
        let session = Self.workspace()
        let model = SceneModel()
        #expect(model.hasFocus(Self.agent, in: session))
        #expect(!model.hasFocus(.diff, in: session))
        model.state.select(.diff, in: session)
        #expect(model.hasFocus(.diff, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func aVisibleTerminalThatIsNotTheMainSelectionDoesNotStealFocus() {
        let session = Self.workspace()
        let model = SceneModel()
        #expect(!model.hasFocus(Self.term, in: session))
    }

    @Test func aStoredFocusWinsOverTheMainSelection() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.term, in: session)
        #expect(model.hasFocus(Self.term, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func aBottomTerminalDoesNotWantFocusWhenTheComposerWasStored() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        #expect(model.hasFocus(Self.agent, in: session))
        #expect(!model.hasFocus(Self.term, in: session))
    }

    @Test func aStoredFocusOnAClosedTabFallsBackToTheMainSelection() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.term, in: session)
        var closed = session
        closed.layout = SessionLayout(main: [Self.agent, .diff])
        #expect(model.hasFocus(Self.agent, in: closed))
        #expect(!model.hasFocus(Self.term, in: closed))
    }

    @Test func focusSurvivesSwitchingSessionsAndEachSessionKeepsItsOwn() {
        let a = Self.workspace("a")
        let b = Self.workspace("b")
        let model = SceneModel()
        model.selectedSessionID = a.id
        model.setFocus(Self.term, in: a)
        model.selectedSessionID = b.id
        model.select(.diff, in: b)
        model.selectedSessionID = a.id
        #expect(model.hasFocus(Self.term, in: a))
        #expect(!model.hasFocus(.diff, in: a))
        #expect(model.hasFocus(.diff, in: b))
        #expect(!model.hasFocus(Self.term, in: b))
    }

    @Test func aNewlyOpenedTerminalIsSelectedAndTakesFocus() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        model.didOpenTerminal(Self.termID, in: session)
        #expect(model.state.selection(in: session).bottom == Self.term)
        #expect(model.hasFocus(Self.term, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    // MARK: Tab selection records focus (#119 review)

    @Test func clickSelectingATerminalTabInMainGivesItFocus() {
        var session = Self.session
        session.layout = SessionLayout(main: [Self.agent, Self.term])
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        model.select(Self.term, in: session)
        #expect(model.state.selection(in: session).main == Self.term)
        #expect(model.hasFocus(Self.term, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func cyclingMainTabsMovesFocusToTheNewTab() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        model.cycleMainTab(1, in: session)
        #expect(model.hasFocus(.diff, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func aRememberedAgentWhileMainShowsTheDiffMakesTheDiffTheTarget() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        model.state.select(.diff, in: session)
        #expect(model.hasFocus(.diff, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func aRememberedTerminalInACollapsedBottomFallsBackToTheMainSelection() {
        var session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.term, in: session)
        session.layout?.bottomCollapsed = true
        #expect(model.hasFocus(Self.agent, in: session))
        #expect(!model.hasFocus(Self.term, in: session))
    }

    @Test func aRememberedTerminalThatIsNotTheSelectedBottomTabFallsBack() {
        var session = Self.workspace()
        let other = Surface.terminal(TerminalID(host: Self.host, local: "t2"))
        session.layout = SessionLayout(main: [Self.agent, .diff], bottom: [Self.term, other])
        let model = SceneModel()
        model.setFocus(Self.term, in: session)
        model.state.select(other, in: session)
        #expect(!model.hasFocus(Self.term, in: session))
        #expect(model.hasFocus(Self.agent, in: session))
    }

    @Test func aTerminalOpenedBeforeTheLayoutArrivesWantsFocusWhenItAppears() {
        let stale = Self.workspace(terminal: Self.term)
        var session = stale
        let opened = TerminalID(host: Self.host, local: "new")
        session.layout = SessionLayout(main: [Self.agent, .diff], bottom: [Self.term, .terminal(opened)])
        session.layout?.bottomCollapsed = true
        let model = SceneModel()
        model.setFocus(Self.agent, in: stale)
        model.willOpenTerminal(opened, in: stale)
        // The panel opens (un-collapsed) before didOpenTerminal runs: the new terminal already wants focus.
        session.layout?.bottomCollapsed = false
        #expect(model.hasFocus(.terminal(opened), in: session))
        model.didOpenTerminal(opened, in: session)
        #expect(model.hasFocus(.terminal(opened), in: session))
    }
}
