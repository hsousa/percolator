import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// Two sessions of one host: main diff + files, bottom two terminals.
private enum RevealFixture {
    static let host = HostID(rawValue: "h")
    static let terminalA = TerminalID(host: host, local: "ta")
    static let terminalB = TerminalID(host: host, local: "tb")

    static func session(_ local: String) -> Session {
        var session = Session(
            id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: "p"), name: local,
            workspace: .root, status: .idle, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        session.layout = SessionLayout(main: [.diff, .files], bottom: [.terminal(terminalA), .terminal(terminalB)])
        return session
    }

    static let shown = session("s")
    static let other = session("o")
    static let project = Project(id: shown.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
}

/// `layout.revealed` (#67) in a window: every window showing the session selects the tab; keyboard focus, host and
/// session never change; other windows are untouched.
@MainActor @Suite(.timeLimit(.minutes(1))) struct LayoutRevealSceneTests {
    private typealias F = RevealFixture

    private final class SnapshotLink: DaemonLink, Sendable {
        let welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: F.host,
            snapshot: Snapshot(projects: [F.project], sessions: [F.shown, F.other]),
            seq: 0
        )
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link = SnapshotLink()
        func connect() async throws -> any DaemonLink { link }
    }

    private static func connectedStore() async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector())
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        return store
    }

    /// A window showing `session` on This Mac with the diff tab chosen (selected and focused) and terminal A below.
    private static func window(showing session: Session) -> SceneModel {
        let scene = SceneModel()
        scene.selectedSessionID = session.id
        scene.select(.diff, in: session)
        return scene
    }

    @Test func everyWindowShowingTheSessionSelectsTheTabAndKeepsFocus() async {
        let store = await Self.connectedStore()
        let first = Self.window(showing: F.shown), second = Self.window(showing: F.shown)
        let elsewhere = Self.window(showing: F.other)
        let elsewhereBefore = elsewhere.state
        for scene in [first, second, elsewhere] {
            scene.reveal(LayoutRevealParams(sessionID: F.shown.id, surface: .terminal(F.terminalB)), on: .local, in: store)
        }
        for scene in [first, second] {
            #expect(scene.state.selection(in: F.shown).bottom == .terminal(F.terminalB))
            #expect(scene.state.selection(in: F.shown).main == .diff)
            #expect(scene.focusedSurface(in: F.shown) == .diff)
            #expect(scene.selectedSessionID == F.shown.id)
            #expect(scene.selectedHost == .local)
        }
        #expect(elsewhere.state == elsewhereBefore)
        await store.stop()
    }

    @Test func aRevealInTheFocusedRegionSelectsWithoutRecordingFocus() async {
        let store = await Self.connectedStore()
        let scene = Self.window(showing: F.shown)
        scene.reveal(LayoutRevealParams(sessionID: F.shown.id, surface: .files), on: .local, in: store)
        #expect(scene.state.selection(in: F.shown).main == .files)
        #expect(scene.state.focus(in: F.shown) == .diff)
        await store.stop()
    }

    @Test func aTabTheLayoutLacksOrAnotherHostsRevealChangesNothing() async {
        let store = await Self.connectedStore()
        let scene = Self.window(showing: F.shown)
        let before = scene.state
        scene.reveal(LayoutRevealParams(sessionID: F.shown.id, surface: .settings), on: .local, in: store)
        scene.reveal(LayoutRevealParams(sessionID: F.shown.id, surface: .files), on: .remote("studio"), in: store)
        #expect(scene.state == before)
        await store.stop()
    }
}
