import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// ⌘L by focus (#1171): a focused text preview's editor makes the window's context `editorFocused` (Go to Line), never a
/// preview without one or another tab.
@MainActor @Suite(.timeLimit(.minutes(1))) struct EditorCommandsTests {
    static let host = HostID(rawValue: "h")
    static let preview = PreviewTabID(host: host, local: "p1")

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

    /// Never answers: the document is only registered, never loaded.
    private struct Source: EditorSource {
        func openEditor(session: SessionID, path: String, unlock: Bool) async throws -> EditorOpening {
            throw CancellationError()
        }
        func editEditor(_ params: EditorEditParams) async throws -> Int { 0 }
        func closeEditor(session: SessionID, bufferID: String) async throws {}
        func selectEditor(_ params: EditorSelectParams) async throws {}
    }

    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
        status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
        layout: SessionLayout(main: [.preview(preview)]), previewTabs: [PreviewTab(id: preview, path: "Sources/App/main.swift")])

    private func connected() async -> (DaemonStore, SceneModel) {
        let project = Project(id: Self.session.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
        let welcome = Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Self.host,
                              snapshot: Snapshot(projects: [project], sessions: [Self.session]), seq: 0)
        let store = DaemonStore(connector: Connector(link: Link(welcome: welcome)))
        store.start()
        #expect(await HostScopeFixtures.eventually { store.session(Self.session.id) != nil })
        let scene = SceneModel()
        scene.selectedSessionID = Self.session.id
        return (store, scene)
    }

    /// A shown editor view stand-in (the document's host while its view is attached).
    private final class Host: EditorTextHost {
        func apply(_ ops: [TextOp], selection: EditorSelection) {}
        func select(_ selection: EditorSelection) {}
        func highlightsChanged() {}
        func highlightsReset() {}
        func scroll(toTop location: Int) {}
    }

    private let host = Host()

    /// `shown`: its view is attached (rendered Markdown, a loading or too-large file show no editor).
    private func document(shown: Bool = true) -> EditorDocument {
        let source = Source()
        let session = EditorSession(key: FilePreviewKey(session: Self.session.id, path: "Sources/App/main.swift"), source: { source })
        let document = EditorDocument(session: session, language: "swift")
        if shown { document.host = host }
        return document
    }

    @Test func aFocusedTextPreviewIsAnEditorFocus() async throws {
        let (store, scene) = await connected()
        let actions = SceneActions(scene: scene, store: store)
        #expect(!actions.commandContext.editorFocused, "no editor registered for the tab yet")
        let document = document()
        scene.setEditor(document, for: Self.preview)
        #expect(actions.commandContext.editorFocused)
        #expect(!actions.commandContext.browserFocused)
        let focused = try #require(actions.focusedEditor)
        #expect(focused.document === document)
        #expect(focused.name == "main.swift")
        await store.stop()
    }

    @Test func aRemovedEditorIsNoFocusAndAStaleRemovalKeepsTheNewer() async {
        let (store, scene) = await connected()
        let actions = SceneActions(scene: scene, store: store)
        let old = document(), new = document()
        scene.setEditor(old, for: Self.preview)
        scene.setEditor(new, for: Self.preview)
        scene.removeEditor(old, for: Self.preview)
        #expect(actions.focusedEditor?.document === new, "the old tab's release leaves the newer editor")
        scene.removeEditor(new, for: Self.preview)
        #expect(!actions.commandContext.editorFocused)
        await store.stop()
    }

    /// The tab holds an editor its body doesn't show (rendered Markdown, loading, too large): ⌘L and Find stay off.
    @Test func anEditorNotShownIsNoEditorFocus() async {
        let (store, scene) = await connected()
        scene.setEditor(document(shown: false), for: Self.preview)
        #expect(!SceneActions(scene: scene, store: store).commandContext.editorFocused)
        await store.stop()
    }

    @Test func noSessionIsNoEditorFocus() async {
        let (store, _) = await connected()
        #expect(SceneActions(scene: SceneModel(), store: store).focusedEditor == nil)
        await store.stop()
    }

    // MARK: View ▸ Wrap Lines (#1172)

    @Test func wrapLinesFollowsAndFlipsTheFocusedTextPreviewsWrap() async {
        let (store, scene) = await connected()
        var actions = SceneActions(scene: scene, store: store)
        #expect(actions.commandContext.previewWraps == nil, "no options: the item is off")
        let options = PreviewTextOptions(defaults: nil)
        actions.previewTextOptions = options
        #expect(actions.commandContext.previewWraps == nil, "no editor shown (rendered Markdown, a placeholder): no lines to wrap")
        let document = document(shown: false)
        scene.setEditor(document, for: Self.preview)
        #expect(actions.commandContext.previewWraps == nil, "its view isn't attached")
        document.host = host
        #expect(actions.commandContext.previewWraps == PreviewTextOptions.wrapDefault)
        actions.toggleWrapLines()
        #expect(options.wraps(tab: Self.preview.description, path: "Sources/App/main.swift") == !PreviewTextOptions.wrapDefault)
        #expect(actions.commandContext.previewWraps == !PreviewTextOptions.wrapDefault)
        actions.toggleWrapLines()
        #expect(actions.commandContext.previewWraps == PreviewTextOptions.wrapDefault)
        await store.stop()
    }

    @Test func noTextPreviewIsNoWrapLines() async {
        let (store, _) = await connected()
        var actions = SceneActions(scene: SceneModel(), store: store)
        actions.previewTextOptions = PreviewTextOptions(defaults: nil)
        #expect(actions.commandContext.previewWraps == nil)
        actions.toggleWrapLines()
        await store.stop()
    }
}
