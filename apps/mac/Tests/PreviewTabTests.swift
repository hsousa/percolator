import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

private enum PreviewFixture {
    static let host = HostID(rawValue: "h")
    static let tab = PreviewTab(id: PreviewTabID(host: host, local: "pv-1"), path: "docs/spec.md")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
        workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )
    static let project = Project(id: session.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PreviewTabTests {
    static let session = PreviewFixture.session

    /// Answers `preview.open` with the fixture tab (or `refusal`) and records the preview requests.
    private final class PreviewLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        private let refusal: ProtocolError?
        private let sent = Mutex<[Request]>([])
        var requests: [Request] { sent.withLock { $0 } }

        init(refusal: ProtocolError? = nil) {
            self.refusal = refusal
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: PreviewFixture.host,
                snapshot: Snapshot(projects: [PreviewFixture.project], sessions: [PreviewFixture.session]), seq: 0
            )
        }

        func request(_ request: Request) async throws -> Response {
            guard case .previewOpen = request else { return .accepted }
            sent.withLock { $0.append(request) }
            if let refusal { return .failure(refusal) }
            return .previewTab(PreviewFixture.tab)
        }

        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private static func connectedStore(_ link: PreviewLink = PreviewLink()) async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        return store
    }

    @Test func openingAPreviewAsksTheDaemonThenSelectsItWhereItLands() async {
        let link = PreviewLink()
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let id = await WorkspaceActions(store: store, scene: scene).openPreview(path: "./docs/spec.md", in: Self.session)
        #expect(id == PreviewFixture.tab.id)
        #expect(link.requests == [.previewOpen(PreviewOpenParams(sessionID: Self.session.id, path: "./docs/spec.md"))])
        var opened = Self.session
        opened.layout = SessionLayout(main: [], side: [.preview(PreviewFixture.tab.id)], sideCollapsed: false)
        opened.previewTabs = [PreviewFixture.tab]
        #expect(scene.state.selection(in: opened).side == .preview(PreviewFixture.tab.id))
    }

    /// #1152: a Diff card's Open asks for the changed file's preview by its workspace-relative path.
    @Test func aDiffCardOpensItsFileInAPreviewTab() async {
        let link = PreviewLink()
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let actions = DiffTab.actions(store: store, scene: scene, session: Self.session.id)
        actions.openFile?("docs/spec.md")
        #expect(await HostScopeFixtures.eventually { !link.requests.isEmpty })
        #expect(link.requests == [.previewOpen(PreviewOpenParams(sessionID: Self.session.id, path: "docs/spec.md"))])
        // A session the store doesn't know (yet) opens nothing.
        DiffTab.actions(store: store, scene: scene, session: SessionID(host: PreviewFixture.host, local: "gone")).openFile?("a.txt")
        #expect(await staysFalse(for: .milliseconds(100)) { link.requests.count > 1 })
    }

    @Test func aRefusedPreviewShowsInTheWindowsAlert() async {
        let store = await Self.connectedStore(PreviewLink(refusal: ProtocolError(code: .outsideWorkspace, message: "outside")))
        let scene = SceneModel()
        let id = await WorkspaceActions(store: store, scene: scene).openPreview(path: "/etc/hosts", in: Self.session)
        #expect(id == nil)
        #expect(scene.errorMessage != nil)
    }

    /// #522: offered only on This Mac and only when the tab found the file a plain document.
    @Test func openInDefaultAppIsOfferedOnlyOnThisMacForAPlainDocument() async {
        let store = await Self.connectedStore()
        let local = PreviewActions(store: store, scene: SceneModel(), session: Self.session.id, onThisMac: true)
        #expect(local.surfaceActions(path: "docs/spec.md", opensInDefaultApp: true) { Data() }.openInDefaultApp != nil)
        #expect(local.surfaceActions(path: "docs/spec.md", opensInDefaultApp: true) { Data() }.save == nil)
        #expect(local.surfaceActions(path: "docs/spec.md", opensInDefaultApp: false) { Data() }.openInDefaultApp == nil)

        let remote = PreviewActions(store: store, scene: SceneModel(), session: Self.session.id, onThisMac: false)
            .surfaceActions(path: "docs/spec.md", opensInDefaultApp: true) { Data() }
        #expect(remote.openInDefaultApp == nil)
        #expect(remote.save != nil)
    }

    /// #522: the tab asks before offering the button: a plain document yes, a script, a missing file or a remote file no.
    @Test func opensInDefaultAppFollowsThePolicy() async throws {
        let files = try TempFolder("preview-open")
        let store = await Self.connectedStore()
        let local = PreviewActions(store: store, scene: SceneModel(), session: Self.session.id, onThisMac: true)
        #expect(await local.opensInDefaultApp(TempFolder.path(try files.file("cv.pdf"))))
        #expect(await !local.opensInDefaultApp(TempFolder.path(try files.file("run.py"))))
        #expect(await !local.opensInDefaultApp(TempFolder.path(files.root.appending(path: "missing.pdf"))))
        let remote = PreviewActions(store: store, scene: SceneModel(), session: Self.session.id, onThisMac: false)
        #expect(await !remote.opensInDefaultApp(TempFolder.path(try files.file("notes.md"))))
    }

    /// #522: a click opens what the link resolves to; a file that turned into something that could run since the check
    /// is revealed in Finder, never opened.
    @Test func aClickOpensTheResolvedDocumentAndRevealsAnythingElse() async throws {
        let files = try TempFolder("preview-open")
        let store = await Self.connectedStore()
        let opened = Mutex<[URL]>([])
        let revealed = Mutex<[URL]>([])
        var actions = PreviewActions(store: store, scene: SceneModel(), session: Self.session.id, onThisMac: true)
        actions.open = { url in opened.withLock { $0.append(url) } }
        actions.revealInFinder = { url in revealed.withLock { $0.append(url) } }
        let pdf = try files.file("cv.pdf")
        let link = try files.symlink("cv-link.pdf", to: pdf)
        let script = try files.file("build.command")
        await actions.openInDefaultApp(TempFolder.path(link))
        await actions.openInDefaultApp(TempFolder.path(script))
        #expect(opened.withLock { $0 }.map(TempFolder.real) == [TempFolder.real(pdf)])
        #expect(opened.withLock { $0 }.map(TempFolder.path) == [TempFolder.real(pdf)])
        #expect(revealed.withLock { $0 } == [script])
    }

    /// Unarchived: the preview follows again; other status changes leave it alone.
    @Test func leavingArchivedRestartsThePreview() async {
        final class Source: FilePreviewSource, @unchecked Sendable {
            let lock = NSLock()
            var follows = 0
            func follow(file path: String, in session: SessionID) async throws -> AsyncStream<FileChange> {
                lock.withLock { follows += 1 }
                throw ProtocolError(code: .invalidRequest, message: "archived")
            }
            func unwatch(file path: String, in session: SessionID) async throws {}
            func readFile(session: SessionID, path: String) async throws -> FileContent { .binary(size: 1) }
            func readFileRange(session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk {
                throw ClientError.connectionClosed
            }
        }
        let source = Source()
        let preview = FilePreviewSession(key: FilePreviewKey(session: Self.session.id, path: "a.md"), source: { source })
        preview.start()
        _ = await HostScopeFixtures.eventually { preview.content != nil }
        PreviewTab.statusChanged(from: .idle, to: .archived, preview: preview)
        PreviewTab.statusChanged(from: .idle, to: .running, preview: preview)
        #expect(source.lock.withLock { source.follows } == 1)
        PreviewTab.statusChanged(from: .archived, to: .idle, preview: preview)
        _ = await HostScopeFixtures.eventually { source.lock.withLock { source.follows } == 2 }
        #expect(source.lock.withLock { source.follows } == 2)
        await preview.stop()
    }

    /// Only a workspace file holds the session's diff (#1158): nothing outside the workspace can be in it.
    @Test func onlyAWorkspaceFileFollowsTheDiff() {
        #expect(PreviewTab.followsDiff("docs/spec.md"))
        #expect(!PreviewTab.followsDiff("/tmp/cv.pdf"))
        #expect(!PreviewTab.followsDiff("~/notes.md"))
    }

    @Test func revealInFilesIsOnlyForWorkspaceFiles() async {
        let store = await Self.connectedStore()
        let actions = PreviewActions(store: store, scene: SceneModel(), session: Self.session.id, onThisMac: true)
        #expect(actions.surfaceActions(path: "docs/spec.md", opensInDefaultApp: false) { Data() }.revealInFiles != nil)
        #expect(actions.surfaceActions(path: "/tmp/cv.pdf", opensInDefaultApp: false) { Data() }.revealInFiles == nil)
    }

    /// #1175: a file with an editor offers Save a Copy; it presents the window's sheet for that session, which goes with
    /// the session or the host.
    @Test func saveCopyPresentsTheWindowsSheetForTheSession() async {
        let store = await Self.connectedStore()
        let scene = SceneModel()
        let actions = PreviewActions(store: store, scene: scene, session: Self.session.id, onThisMac: true)
        #expect(actions.surfaceActions(path: "docs/spec.md", opensInDefaultApp: false) { Data() }.saveCopy == nil)
        let editor = EditorSession(key: FilePreviewKey(session: Self.session.id, path: "docs/spec.md"), source: { nil })
        let saveCopy = actions.surfaceActions(path: "docs/spec.md", opensInDefaultApp: false, editor: editor) { Data() }.saveCopy
        #expect(saveCopy != nil)
        saveCopy?()
        #expect(scene.saveCopy?.session == Self.session.id)
        #expect(scene.saveCopy?.model.name == "spec copy.md")
        #expect(scene.sheet(pairing: false) == .saveCopy)
        #expect(scene.hasOtherPresentation)
    }

    @Test func copyPathCopiesTheAbsolutePath() async {
        let store = await Self.connectedStore()
        let copied = Mutex<[String]>([])
        var actions = PreviewActions(store: store, scene: SceneModel(), session: Self.session.id, onThisMac: false)
        actions.pasteboard = MessagePasteboard { value in copied.withLock { $0.append(value) } }
        actions.surfaceActions(path: "docs/spec.md", opensInDefaultApp: false) { Data() }.copyPath()
        actions.surfaceActions(path: "/tmp/cv.pdf", opensInDefaultApp: false) { Data() }.copyPath()
        #expect(copied.withLock { $0 } == ["/tmp/demo/docs/spec.md", "/tmp/cv.pdf"])
    }

    @Test func saveWritesTheFetchedBytesWherePickedAndAFailedReadAlerts() async throws {
        let store = await Self.connectedStore()
        let scene = SceneModel()
        let folder = FileManager.default.temporaryDirectory.appending(path: "preview-save-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "cv.pdf")
        let named = Mutex<String?>(nil)
        var actions = PreviewActions(store: store, scene: scene, session: Self.session.id, onThisMac: false)
        actions.choose = { panel, _ in
            named.withLock { $0 = panel.nameFieldStringValue }
            return target
        }
        await actions.save("/tmp/out/cv.pdf", window: nil) { Data("%PDF-1".utf8) }
        #expect(named.withLock { $0 } == "cv.pdf")
        #expect(try Data(contentsOf: target) == Data("%PDF-1".utf8))
        #expect(scene.errorMessage == nil)

        await actions.save("/tmp/out/cv.pdf", window: nil) { throw ProtocolError(code: .fileTooLarge, message: "too large") }
        #expect(scene.errorMessage != nil)

        // Cancelled: nothing read, nothing written.
        actions.choose = { _, _ in nil }
        let read = Mutex(false)
        await actions.save("/tmp/out/cv.pdf", window: nil) {
            read.withLock { $0 = true }
            return Data()
        }
        #expect(!read.withLock { $0 })
    }

    @Test func aSavedRemoteFileIsQuarantinedAndOneThatCantBeIsRemovedAndAlerts() async throws {
        let store = await Self.connectedStore()
        let scene = SceneModel()
        let folder = try TempFolder("preview-quarantine")
        let target = folder.root.appending(path: "run.command")
        var actions = PreviewActions(store: store, scene: scene, session: Self.session.id, onThisMac: false)
        actions.quarantine = { FileQuarantine(origin: URL(string: "wss://studio.example.com")!) }
        actions.choose = { _, _ in target }
        await actions.save("/tmp/out/run.command", window: nil) { Data("echo\n".utf8) }
        #expect(TempFolder.isQuarantined(target))
        #expect(scene.errorMessage == nil)

        struct Refused: Error {}
        actions.quarantine = { FileQuarantine(origin: URL(string: "wss://studio.example.com")!) { _, _ in throw Refused() } }
        await actions.save("/tmp/out/run.command", window: nil) { Data("echo\n".utf8) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(scene.errorMessage == FileQuarantine.Failure(name: "run.command").errorDescription)
    }

    @Test func revealInFilesSelectsTheFileWithItsFoldersAndAsksAnOpenTab() async {
        let store = await Self.connectedStore()
        let scene = SceneModel()
        await WorkspaceActions(store: store, scene: scene).revealInFiles("docs/specs/a.md", in: Self.session)
        #expect(scene.state.filesState(for: Self.session.id) == FilesViewState(expanded: ["docs", "docs/specs"], selected: "docs/specs/a.md"))
        #expect(scene.filesReveals[Self.session.id] == "docs/specs/a.md")
    }
}
