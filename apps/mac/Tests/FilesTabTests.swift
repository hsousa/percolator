import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct FilesTabTests {
    static let host = HostID(rawValue: "h")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
        workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )
    static let project = Project(id: session.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)

    /// A tree over a session with no connection: nothing is listed or read, selection and expansion still change.
    private func tree(in scene: SceneModel) -> FileTreeModel {
        FilesTab.makeModel(files: FilesSession(session: Self.session.id, source: { nil }), scene: scene, session: Self.session.id)
    }

    @Test func theTreeStartsFromTheWindowsSavedState() {
        let scene = SceneModel()
        scene.state.setFilesState(FilesViewState(expanded: ["Sources"], selected: "Sources/main.swift"), for: Self.session.id)
        let model = tree(in: scene)
        #expect(model.expanded == ["Sources"])
        #expect(model.selection == "Sources/main.swift")
    }

    @Test func expandingAndSelectingIsSavedInTheWindowsState() {
        let scene = SceneModel()
        let model = tree(in: scene)
        model.toggleNow("Sources")
        model.choose("Sources/main.swift")
        #expect(scene.state.filesState(for: Self.session.id) == FilesViewState(expanded: ["Sources"], selected: "Sources/main.swift"))
        model.toggleNow("Sources")
        #expect(scene.state.filesState(for: Self.session.id) == FilesViewState(selected: "Sources/main.swift"))
        // Another window's state is its own.
        #expect(SceneModel().state.filesState(for: Self.session.id).isEmpty)
    }

    @Test func openingFilesFocusesAnOpenTabWithoutAskingTheDaemon() async {
        var session = Self.session
        session.layout = SessionLayout(main: [.diff, .files])
        let model = SceneModel()
        model.state.select(.diff, in: session)
        let actions = WorkspaceActions(store: DaemonStore(connector: HostScopeFixtures.NeverConnects()), scene: model)
        await actions.openFiles(in: session)
        #expect(model.state.selection(in: session).main == .files)
        #expect(model.errorMessage == nil)
    }

    /// A daemon whose snapshot holds `session` and `project`; records each `layout.apply` and answers with the session's
    /// main region after the opened tabs.
    private final class LayoutLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        private let session: Session
        private let sent = Mutex<[[LayoutOp]]>([])
        var applied: [[LayoutOp]] { sent.withLock { $0 } }

        init(session: Session, project: Project) {
            self.session = session
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: session.id.host,
                snapshot: Snapshot(projects: [project], sessions: [session]), seq: 0
            )
        }

        func request(_ request: Request) async throws -> Response {
            guard case .layoutApply(let params) = request else { return .accepted }
            sent.withLock { $0.append(params.ops) }
            return .session(Self.opening(params.ops, in: session))
        }

        /// `session` after the daemon opened each `openTab` surface it lacks (last in main).
        static func opening(_ ops: [LayoutOp], in session: Session) -> Session {
            var updated = session
            var layout = session.effectiveLayout
            for op in ops {
                switch op {
                case .openTab(let surface, let region, _) where layout.region(of: surface) == nil:
                    layout.setSurfaces(layout.surfaces(in: region) + [surface], in: region)
                case .setCollapsed(.side, let collapsed): layout.sideCollapsed = collapsed
                case .setCollapsed(.bottom, let collapsed): layout.bottomCollapsed = collapsed
                default: break
                }
            }
            updated.layout = layout
            return updated
        }

        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private static func connectedStore(_ link: LayoutLink) async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        return store
    }

    /// The session with a Settings tab first: an unselected main region shows it, so selecting a new tab is visible.
    static var tabbed: Session {
        var session = Self.session
        session.layout = SessionLayout(main: [.settings])
        return session
    }

    @Test func openingFilesThatAreNotOpenAsksTheDaemonToOpenOneTabThenSelectsIt() async {
        let link = LayoutLink(session: Self.tabbed, project: Self.project)
        let store = await Self.connectedStore(link)
        let model = SceneModel()
        let opened = LayoutLink.opening([.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)], in: Self.tabbed)
        #expect(model.state.selection(in: opened).main == .settings)
        await WorkspaceActions(store: store, scene: model).openFiles(in: Self.tabbed)
        // #666: beside the transcript, showing the collapsed side region.
        #expect(link.applied == [[.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)]])
        #expect(model.errorMessage == nil)
        #expect(model.state.selection(in: opened).side == .files)
        await store.stop()
    }

    @Test func openInDiffOpensTheDiffTabScrolledToThePath() async {
        let link = LayoutLink(session: Self.tabbed, project: Self.project)
        let store = await Self.connectedStore(link)
        #expect(store.session(Self.session.id) != nil)
        let model = SceneModel()
        let opened = LayoutLink.opening([.openTab(.diff, in: .side, at: nil), .setCollapsed(.side, false)], in: Self.tabbed)
        let actions = FilesTab.actions(store: store, scene: model, session: Self.session.id, onThisMac: true)
        // #1154: a window left on another scope comes back to Session, where the Files marks' changes are.
        var shown = DiffReviewState()
        shown.scope = .uncommitted
        model.diffReviews[Self.session.id] = shown
        actions.openInDiff("README.md")
        // Diff is side's only tab in `opened`, so its selection reads diff at once: wait for the request instead.
        #expect(await HostScopeFixtures.eventually { !link.applied.isEmpty && model.state.selection(in: opened).side == .diff })
        // #666: beside the transcript, showing the collapsed side region.
        #expect(link.applied == [[.openTab(.diff, in: .side, at: nil), .setCollapsed(.side, false)]])
        #expect(model.diffReviews[Self.session.id]?.scrollTarget == "README.md")
        #expect(model.diffReviews[Self.session.id]?.scope == .session)
        await store.stop()
    }

    @Test func copyPathWritesTheWorkspaceRelativePath() {
        let name = NSPasteboard.Name("percolator-tests-\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: name)
        defer { pasteboard.releaseGlobally() }
        let actions = FilesTab.actions(
            store: DaemonStore(connector: HostScopeFixtures.NeverConnects()), scene: SceneModel(), session: Self.session.id,
            onThisMac: true, pasteboard: .named(name)
        )
        actions.copyPath("Sources/main.swift")
        #expect(pasteboard.string(forType: .string) == "Sources/main.swift")
    }

    @MainActor private final class Revealed {
        var urls: [URL] = []
    }

    @Test func revealIsOfferedOnThisMacOnlyAndFindsTheRootWhenUsed() async {
        let link = LayoutLink(session: Self.session, project: Self.project)
        let store = await Self.connectedStore(link)
        let revealed = Revealed()
        let local = FilesTab.actions(
            store: store, scene: SceneModel(), session: Self.session.id, onThisMac: true, revealInFinder: { revealed.urls.append($0) })
        local.reveal?("Sources/main.swift")
        #expect(revealed.urls.map { $0.path(percentEncoded: false) } == ["/tmp/demo/Sources/main.swift"])
        #expect(FilesTab.actions(store: store, scene: SceneModel(), session: Self.session.id, onThisMac: false).reveal == nil)
        // A session the store doesn't know (yet) reveals nothing.
        let unknown = FilesTab.actions(
            store: store, scene: SceneModel(), session: SessionID(host: Self.host, local: "gone"), onThisMac: true,
            revealInFinder: { revealed.urls.append($0) })
        unknown.reveal?("a.txt")
        #expect(revealed.urls.count == 1)
        await store.stop()
    }

    @Test func openInDiffScrollsToThePathInThisWindowOnly() async {
        let model = SceneModel(), other = SceneModel()
        let store = DaemonStore(connector: HostScopeFixtures.NeverConnects())
        await WorkspaceActions(store: store, scene: model).openDiff(in: Self.session, selecting: "Sources/main.swift")
        #expect(model.diffReviews[Self.session.id]?.scrollTarget == "Sources/main.swift")
        #expect(other.diffReviews.isEmpty)
        // Show Diff (no path) keeps whatever the window asked for.
        await WorkspaceActions(store: store, scene: model).openDiff(in: Self.session)
        #expect(model.diffReviews[Self.session.id]?.scrollTarget == "Sources/main.swift")
    }

    @Test func openInDiffKeepsTheWindowsReviewOfTheSession() async {
        let model = SceneModel()
        let viewed = DiffFileSummary(path: "a.txt", status: .modified, additions: 1, deletions: 0, hash: "h1")
        var review = DiffReviewState()
        review.setViewed(viewed, true)
        review.wrapLines = true
        model.diffReviews[Self.session.id] = review
        let store = DaemonStore(connector: HostScopeFixtures.NeverConnects())
        await WorkspaceActions(store: store, scene: model).openDiff(in: Self.session, selecting: "b.txt")
        let kept = model.diffReviews[Self.session.id]
        #expect(kept?.scrollTarget == "b.txt")
        #expect(kept?.isViewed(viewed) == true)
        #expect(kept?.wrapLines == true)
    }

    @Test func theWorkspaceIsTheProjectsFolderOrTheWorktree() {
        #expect(FilesTab.workspaceRoot(of: Self.session, projects: [Self.project]) == "/tmp/demo")
        #expect(FilesTab.workspaceRoot(of: Self.session, projects: []) == nil)
        var worktree = Self.session
        worktree.workspace = .worktree(path: "/tmp/wt/feature", branch: "feature", baseRef: nil, owned: true)
        #expect(FilesTab.workspaceRoot(of: worktree, projects: [Self.project]) == "/tmp/wt/feature")
    }

    @Test func revealGetsTheAbsolutePathOfAWorkspaceRelativeOne() {
        #expect(FilesTab.revealURL(root: "/tmp/demo", path: "Sources/main.swift").path(percentEncoded: false) == "/tmp/demo/Sources/main.swift")
        #expect(FilesTab.revealURL(root: "/tmp/demo", path: "My File.txt").path(percentEncoded: false) == "/tmp/demo/My File.txt")
        #expect(FilesTab.revealURL(root: "/tmp/demo", path: "").path(percentEncoded: false) == "/tmp/demo/")
        #expect(FilesTab.revealURL(root: "/tmp/demo", path: "a.txt").isFileURL)
    }

    @Test func unarchivingTheSessionFollowsItsFilesAgain() async {
        let source = RefusingOnceSource()
        let files = FilesSession(session: Self.session.id, source: { source })
        files.start()
        #expect(await waitFor { files.phase == .unavailable("archived") })
        // Still archived: nothing to retry.
        FilesTab.statusChanged(to: .archived, files: files)
        #expect(files.phase == .unavailable("archived"))
        FilesTab.statusChanged(to: .idle, files: files)
        #expect(await waitFor { files.phase == .live })
        #expect(source.follows.withLock { $0 } == 2)
        FilesTab.statusChanged(to: .idle, files: nil)
        source.feed.finish()
        await files.stop()
    }

    // MARK: Diff reviews (#1152: per window and session)

    @Test func diffReviewsBelongToTheHostTheyWereMadeOn() {
        let model = SceneModel()
        model.diffReviews[Self.session.id] = DiffReviewState(wrapLines: true)
        model.selectHost(.local)
        #expect(model.diffReviews[Self.session.id]?.wrapLines == true)
        model.selectHost(.remote("studio"))
        #expect(model.diffReviews.isEmpty)
    }

    @Test func diffReviewsGoWithArchivedAndRemovedSessions() {
        let model = SceneModel()
        var archived = Self.session
        archived.id = SessionID(host: Self.host, local: "archived")
        archived.status = .archived
        let gone = SessionID(host: Self.host, local: "gone")
        let review = DiffReviewState(wrapLines: true)
        model.diffReviews = [Self.session.id: review, archived.id: review, gone: review]
        model.reconcile(with: [Self.session, archived])
        #expect(model.diffReviews == [Self.session.id: review])
    }
}

/// Refuses the first follow as the daemon does an archived session's (`invalidRequest`), accepts the next.
private final class RefusingOnceSource: FilesSource {
    let follows = Mutex(0)
    let stream: AsyncStream<FilesChanged>
    let feed: AsyncStream<FilesChanged>.Continuation

    init() { (stream, feed) = AsyncStream.makeStream(of: FilesChanged.self) }

    func follow(files: SessionID) async throws -> AsyncStream<FilesChanged> {
        let count = follows.withLock { value in
            value += 1
            return value
        }
        if count == 1 { throw ProtocolError(code: .invalidRequest, message: "archived") }
        return stream
    }

    func unsubscribe(files: SessionID) async throws {}
    func listFiles(session: SessionID, path: String) async throws -> FileListing { FileListing(entries: []) }
    func readFile(session: SessionID, path: String) async throws -> FileContent { throw ProtocolError(code: .notFound, message: path) }
    func searchFiles(session: SessionID, query: String) async throws -> FileSearchResult { FileSearchResult(paths: [], truncated: false) }
}
