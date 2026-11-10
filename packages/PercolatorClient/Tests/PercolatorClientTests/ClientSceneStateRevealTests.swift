import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `layout.revealed` (#67): a window showing the session selects the tab in its region; focus, host and session stay.
@Suite(.timeLimit(.minutes(1))) struct ClientSceneStateRevealTests {
    static let project = Fixtures.project()
    static let terminalA = TerminalID(host: Fixtures.host, local: "ta")
    static let terminalB = TerminalID(host: Fixtures.host, local: "tb")
    static let remote = HostRef.remote("mac-b")

    /// main: agent + diff; bottom: two terminals; side: files + settings.
    static func session(_ name: String = "main") -> Session {
        var session = Fixtures.session(name, in: project)
        let agent = Surface.agent(session.agents[0].id)
        session.layout = SessionLayout(
            main: [agent, .diff], bottom: [.terminal(terminalA), .terminal(terminalB)], side: [.files, .settings]
        )
        return session
    }

    static func showing(_ session: Session, host: HostRef? = nil) -> ClientSceneState {
        var state = ClientSceneState(selectedHost: host, selectedSession: session.id)
        state.setFocus(.agent(session.agents[0].id), in: session)
        return state
    }

    /// `#expect` can't take a mutating call: applies here, returns whether it did.
    static func reveal(
        _ state: inout ClientSceneState, _ surface: Surface, of id: SessionID, on host: HostRef = .local, session: Session?
    ) -> Bool {
        state.reveal(LayoutRevealParams(sessionID: id, surface: surface), on: host, session: session)
    }

    @Test(arguments: [
        (Surface.diff, LayoutRegion.main),
        (Surface.terminal(terminalB), LayoutRegion.bottom),
        (Surface.settings, LayoutRegion.side),
    ])
    func selectsTheTabInItsRegionAndLeavesFocus(_ surface: Surface, _ region: LayoutRegion) {
        let session = Self.session()
        var state = Self.showing(session)
        let before = state
        let applied = Self.reveal(&state, surface, of: session.id, session: session)
        #expect(applied)
        #expect(state.selection(in: session)[region] == surface)
        #expect(state.focus == before.focus)
        #expect(state.selectedSession == session.id)
        #expect(state.selectedHost == nil)
        // The other regions keep what they showed.
        for other in LayoutRegion.allCases where other != region {
            #expect(state.selection(in: session)[other] == before.selection(in: session)[other])
        }
    }

    @Test func aTabNotInTheLayoutIsIgnored() {
        let session = Self.session()
        var state = Self.showing(session)
        let before = state
        let gone = Self.reveal(&state, .terminal(TerminalID(host: Fixtures.host, local: "gone")), of: session.id, session: session)
        let unknown = Self.reveal(&state, .unknown(kind: "x", id: nil), of: session.id, session: session)
        #expect(!gone)
        #expect(!unknown)
        #expect(state == before)
    }

    @Test func anotherSessionsRevealIsIgnored() {
        let shown = Self.session("main")
        let other = Self.session("other")
        var state = Self.showing(shown)
        let before = state
        let applied = Self.reveal(&state, .diff, of: other.id, session: other)
        #expect(!applied)
        #expect(state == before)
    }

    @Test func aRevealFromAnotherHostIsIgnored() {
        let session = Self.session()
        var local = Self.showing(session)
        let localBefore = local
        let remoteOnLocal = Self.reveal(&local, .diff, of: session.id, on: Self.remote, session: session)
        #expect(!remoteOnLocal)
        #expect(local == localBefore)

        var remote = Self.showing(session, host: Self.remote)
        let remoteBefore = remote
        let localOnRemote = Self.reveal(&remote, .diff, of: session.id, on: .local, session: session)
        #expect(!localOnRemote)
        #expect(remote == remoteBefore)
        let remoteOnRemote = Self.reveal(&remote, .diff, of: session.id, on: Self.remote, session: session)
        #expect(remoteOnRemote)
        #expect(remote.selection(in: session).main == .diff)
        #expect(remote.focus == remoteBefore.focus)
    }

    @Test func aSessionTheStoreDoesNotKnowIsIgnored() {
        let session = Self.session()
        var state = Self.showing(session)
        let before = state
        let applied = Self.reveal(&state, .diff, of: session.id, session: nil)
        #expect(!applied)
        #expect(state == before)
    }

    @Test func noSelectedSessionIgnoresEveryReveal() {
        let session = Self.session()
        var state = ClientSceneState()
        let applied = Self.reveal(&state, .diff, of: session.id, session: session)
        #expect(!applied)
        #expect(state == ClientSceneState())
    }
}
