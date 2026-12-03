import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// An agent's `layout.reveal` with a range (#1174) in a window: the preview tab is selected and its editor selects the
/// range, at once when the editor is up, else once the tab's editor registers.
@MainActor @Suite(.timeLimit(.minutes(1))) struct EditorRevealSceneTests {
    static let host = HostID(rawValue: "h")
    static let preview = PreviewTabID(host: host, local: "p1")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
        status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
        layout: SessionLayout(main: [.diff, .preview(preview), .preview(picture)]),
        previewTabs: [PreviewTab(id: preview, path: "a.txt"), PreviewTab(id: picture, path: "logo.png")])
    static let picture = PreviewTabID(host: host, local: "p2")

    private struct Link: DaemonLink {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async {}
    }

    private struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    /// Holds one buffer of `text`; edits and selections are accepted.
    private struct Source: EditorSource {
        let text: String
        func openEditor(session: SessionID, path: String, unlock: Bool) async throws -> EditorOpening {
            let buffer = EditorBuffer(bufferID: "b", epoch: "e", revision: 0, text: text, author: TextAuthor("c1"), lineEnding: .lf)
            return EditorOpening(opened: EditorOpened(editable: true, buffer: buffer), events: AsyncStream.makeStream(of: EditorEvent.self).stream)
        }
        func editEditor(_ params: EditorEditParams) async throws -> Int { 0 }
        func closeEditor(session: SessionID, bufferID: String) async throws {}
        func selectEditor(_ params: EditorSelectParams) async throws {}
    }

    private func connected() async -> (DaemonStore, SceneModel) {
        let project = Project(id: Self.session.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
        let welcome = Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Self.host,
                              snapshot: Snapshot(projects: [project], sessions: [Self.session]), seq: 0)
        let store = DaemonStore(connector: Connector(link: Link(welcome: welcome)))
        store.start()
        #expect(await HostScopeFixtures.eventually { store.session(Self.session.id) != nil })
        let scene = SceneModel()
        scene.selectedSessionID = Self.session.id
        scene.select(.diff, in: Self.session)
        return (store, scene)
    }

    private func openDocument(_ text: String) async -> EditorDocument {
        let source = Source(text: text)
        let session = EditorSession(key: FilePreviewKey(session: Self.session.id, path: "a.txt"), source: { source })
        session.start()
        #expect(await HostScopeFixtures.eventually { session.phase == .open })
        return EditorDocument(session: session, language: nil)
    }

    private func reveal(_ range: EditorLineRange?, surface: Surface = .preview(preview)) -> LayoutRevealParams {
        LayoutRevealParams(sessionID: Self.session.id, surface: surface, selection: range)
    }

    @Test func aShownEditorSelectsTheRange() async {
        let (store, scene) = await connected()
        let document = await openDocument("one\ntwo\nthree\n")
        scene.setEditor(document, for: Self.preview)
        scene.reveal(reveal(EditorLineRange(line: 2)), on: .local, in: store)
        #expect(scene.selection(in: Self.session).main == .preview(Self.preview))
        #expect(document.selection == EditorSelection(location: 4, length: 3))
        await document.session.stop()
        await store.stop()
    }

    @Test func anEditorRegisteredLaterTakesTheRange() async {
        let (store, scene) = await connected()
        scene.reveal(reveal(EditorLineRange(line: 3)), on: .local, in: store)
        let document = await openDocument("one\ntwo\nthree\n")
        scene.setEditor(document, for: Self.preview)
        #expect(document.selection == EditorSelection(location: 8, length: 5))
        // Taken once: a later editor for the tab keeps its own place.
        let later = await openDocument("one\ntwo\nthree\n")
        scene.setEditor(later, for: Self.preview)
        #expect(later.selection == EditorSelection(location: 0))
        await document.session.stop()
        await later.session.stop()
        await store.stop()
    }

    /// An image tab never gets an editor: the range isn't held for a later one under that id.
    @Test func aRangeForAPictureIsNotHeld() async {
        let (store, scene) = await connected()
        scene.reveal(reveal(EditorLineRange(line: 2), surface: .preview(Self.picture)), on: .local, in: store)
        #expect(scene.selection(in: Self.session).main == .preview(Self.picture))
        let document = await openDocument("one\ntwo\n")
        scene.setEditor(document, for: Self.picture)
        #expect(document.selection == EditorSelection(location: 0))
        await document.session.stop()
        await store.stop()
    }

    @Test func aRevealWithoutARangeOrForAnotherHostLeavesTheEditor() async {
        let (store, scene) = await connected()
        let document = await openDocument("one\ntwo\n")
        scene.setEditor(document, for: Self.preview)
        scene.reveal(reveal(nil), on: .local, in: store)
        #expect(document.selection == EditorSelection(location: 0))
        scene.reveal(reveal(EditorLineRange(line: 2)), on: .remote("other"), in: store)
        #expect(document.selection == EditorSelection(location: 0))
        await document.session.stop()
        await store.stop()
    }
}
