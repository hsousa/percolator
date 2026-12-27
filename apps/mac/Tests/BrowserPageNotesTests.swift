import AppKit
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// A daemon tab for the page view and its notes at once.
@MainActor @Observable
private final class NotesSource: BrowserTabSource, BrowserNotesSource {
    var sessions: [SessionID: Session] = [:]
    var linkGeneration = 0
    @ObservationIgnored var inputs: [[String: String]] = []
    @ObservationIgnored var lookups: [PageElementQuery] = []
    @ObservationIgnored var adds: [PageElementQuery] = []

    func session(_ id: SessionID) -> Session? { sessions[id] }
    func setBrowserGeometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport { BrowserViewport(w: params.w, h: params.h, scale: 1) }
    func sendBrowserInput(_ params: BrowserInputParams) async throws { inputs.append(params.args) }
    func browserViewerEvents(for tab: BrowserTabID, surface: BrowserSurface) -> AsyncStream<BrowserViewerKind> { AsyncStream { _ in } }
    func setBrowserViewer(_ tab: BrowserTabID, attached: Bool, surface: BrowserSurface?) async throws {}
    func answerBrowserNative(_ params: BrowserNativeAnswerParams) async throws {}

    func browserNotesEvents(for tab: BrowserTabID) -> AsyncStream<BrowserNotes> { AsyncStream { _ in } }
    func browserNotes(of tab: BrowserTabID) async throws -> BrowserNotes { BrowserNotes(sessionID: BrowserPageNotesTests.key.session, tabID: tab, notes: []) }
    func lookUpPageElement(_ params: BrowserNoteLookupParams) async throws -> BrowserNoteFound {
        lookups.append(params.query)
        return BrowserNoteFound(view: nil, element: BrowserPageNotesTests.element)
    }
    func addBrowserNote(_ params: BrowserNoteAddParams) async throws -> PromptNote {
        adds.append(params.query)
        return PromptNote(id: "n", text: "", target: .element(BrowserPageNotesTests.element))
    }
    func editBrowserNote(_ params: BrowserNoteEditParams) async throws {}
    func removeBrowserNote(_ target: BrowserNoteTarget) async throws {}
    func setBrowserNotesAgent(_ params: BrowserNoteAgentParams) async throws {}
    func sendBrowserNotes(_ params: BrowserNoteSendParams) async throws {}

    func sent(_ type: String) -> Bool { inputs.contains { $0["type"] == type } }
}

/// #1646: notes mode over both page views: pointer and keys pick, the page only scrolls and zooms.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserPageNotesTests {
    static let host = HostID(rawValue: "h")
    static let key = BrowserTabKey(session: SessionID(host: host, local: "s"), tab: BrowserTabID(host: host, local: "b"))
    nonisolated static let element = PageElement(selector: ["#a"], tag: "a", x: 0, y: 0, width: 0.1, height: 0.1)
    static func agent(_ local: String) -> AgentID { AgentID(host: host, local: local) }

    static func session(agents: [String] = ["a1"]) -> Session {
        var session = Session(
            id: key.session, projectID: ProjectID(host: host, local: "p"), name: "s", workspace: .root, status: .idle,
            agents: agents.map { Agent(id: agent($0), conversationID: nil, previousConversationIDs: []) },
            createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1))
        session.browserTabs = [BrowserTab(id: key.tab, url: "https://a.test/", contextID: 2)]
        return session
    }

    private func notes() -> (NotesSource, BrowserNotesModel) {
        let source = NotesSource()
        source.sessions[Self.key.session] = Self.session()
        let model = BrowserNotesModel(key: Self.key, source: source)
        model.setShown(true)
        model.activate()
        return (source, model)
    }

    private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func press(
        _ code: UInt16, _ type: NSEvent.EventType, _ characters: String = "", flags: NSEvent.ModifierFlags = [], in window: NSWindow
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func press(_ code: UInt16, _ characters: String = "", flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try press(code, .keyDown, characters, flags: flags, in: window)
    }

    private func scroll() throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0))
        return try #require(NSEvent(cgEvent: event))
    }

    @Test func overThisMacsPageInputPicksAndOnlyScrollingReachesIt() async throws {
        let (source, notes) = notes()
        let tab = BrowserTabModel(key: Self.key, source: source)
        tab.start()
        let view = BrowserSurfaceView(model: tab)
        let window = TestWindow(size: NSSize(width: 300, height: 200))
        window.contentView = view
        #expect(await waitFor { view.hostedContext == 2 })
        var messageRequests = 0
        view.notes = BrowserNotesInput(model: notes) { messageRequests += 1 }
        window.makeFirstResponder(view)

        view.mouseMoved(with: try mouse(.mouseMoved, 30, 150, in: window))
        #expect(await waitFor { source.lookups.contains(PageElementQuery(x: 0.1, y: 0.25)) }, "from the top left")
        view.mouseDown(with: try mouse(.leftMouseDown, 150, 50, in: window))
        #expect(source.adds.isEmpty, "a click ends with its up")
        view.mouseUp(with: try mouse(.leftMouseUp, 150, 50, in: window))
        #expect(await waitFor { source.adds == [PageElementQuery(x: 0.5, y: 0.75)] })
        #expect(await waitFor { notes.editing != nil })

        view.keyDown(with: try press(126, in: window))
        #expect(await waitFor { source.lookups.contains { $0.move == .parent } })
        view.keyDown(with: try press(48, "\t", in: window))
        #expect(messageRequests == 1)
        view.keyDown(with: try press(0, "a", in: window))
        #expect(!view.performKeyEquivalent(with: try press(15, "r", flags: .command, in: window)), "⌘-keys are the app's")
        view.scrollWheel(with: try scroll())
        #expect(await waitFor { source.sent("scroll") })
        #expect(!source.sent("mouse") && !source.sent("key") && !source.sent("text"))

        view.keyDown(with: try press(53, in: window))
        #expect(notes.editing == nil && notes.isActive)
        view.keyDown(with: try press(53, in: window))
        #expect(!notes.isActive)
        view.notes = nil
        view.mouseDown(with: try mouse(.leftMouseDown, 150, 50, in: window))
        #expect(await waitFor { source.sent("mouse") }, "the page's again")
        window.contentView = nil
        await tab.stop()
    }

    /// The pointer maps onto the video; the letterbox around it is no page.
    @Test func overAnotherMacsVideoThePointerMapsOntoThePicture() async throws {
        let (source, notes) = notes()
        let viewport = BrowserRemoteViewport()
        var sent: [BrowserRemoteInput] = []
        let view = BrowserRemoteSurfaceView(viewport: viewport, actions: .init(send: { sent.append($0) }, copySelection: { _ in nil }))
        let window = TestWindow(size: NSSize(width: 400, height: 200))
        window.contentView = view
        view.setFrameSize(NSSize(width: 400, height: 200))
        viewport.mapping.videoSize = CGSize(width: 200, height: 200)
        // A button held when the mode begins is let go.
        view.mouseDown(with: try mouse(.leftMouseDown, 200, 100, in: window))
        #expect(sent.count == 1)
        view.notes = BrowserNotesInput(model: notes) {}
        #expect(sent.count == 2 && view.heldButton == nil)

        view.mouseDown(with: try mouse(.leftMouseDown, 20, 100, in: window))
        view.mouseUp(with: try mouse(.leftMouseUp, 20, 100, in: window))
        #expect(!notes.isAdding, "the letterbox")
        view.mouseDown(with: try mouse(.leftMouseDown, 150, 150, in: window))
        view.mouseUp(with: try mouse(.leftMouseUp, 150, 150, in: window))
        #expect(await waitFor { source.adds == [PageElementQuery(x: 0.25, y: 0.25)] })
        view.keyDown(with: try press(0, "a", in: window))
        view.perform(.paste)
        #expect(sent.count == 2)
        view.scrollWheel(with: try scroll())
        #expect(sent.count == 3)
        window.contentView = nil
    }

    /// What the page holds when the mode begins is let go, and a key the mode took never sends its up.
    @Test func keysNeverStraddleTheMode() async throws {
        let (source, notes) = notes()
        let tab = BrowserTabModel(key: Self.key, source: source)
        tab.start()
        let view = BrowserSurfaceView(model: tab)
        let window = TestWindow(size: NSSize(width: 300, height: 200))
        window.contentView = view
        #expect(await waitFor { view.hostedContext == 2 })
        view.keyDown(with: try press(0, "a", in: window))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(await waitFor { source.sent("key") && view.hasMarkedText() })
        view.notes = BrowserNotesInput(model: notes) {}
        #expect(!view.hasMarkedText())
        #expect(await waitFor { source.inputs.contains { $0["type"] == "key" && $0["phase"] == "up" } })

        view.keyDown(with: try press(53, in: window))
        view.notes = nil
        view.keyUp(with: try press(53, .keyUp, in: window))
        view.scrollWheel(with: try scroll())
        #expect(await waitFor { source.sent("scroll") }, "sent after the up")
        #expect(!source.inputs.contains { $0["type"] == "key" && $0["code"] == "53" }, "the page saw no down")
        window.contentView = nil
        await tab.stop()
    }

    /// Leaving the mode from a field over the page gives the page the keys; from anywhere else nothing moves.
    @Test func thePageTakesOverTheKeysOfTheFieldsLyingOverIt() {
        let window = TestWindow(size: NSSize(width: 300, height: 200))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = content
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 150))
        let over = NSTextView(frame: NSRect(x: 50, y: 20, width: 100, height: 20))
        let beside = NSTextView(frame: NSRect(x: 50, y: 160, width: 100, height: 20))
        for view in [page, over, beside] { content.addSubview(view) }
        window.makeFirstResponder(over)
        #expect(page.keysLieOver)
        window.makeFirstResponder(beside)
        #expect(!page.keysLieOver)
        window.makeFirstResponder(nil)
        #expect(page.keysLieOver, "the field that had them is gone")
        window.contentView = nil
    }

    @Test func thePageTakesTheKeysWhenTheModeBeginsAndWhenAsked() {
        let follower = BrowserNotesFocusFollower()
        follower.start(at: 3)
        #expect(!follower.takes(3, entered: false))
        #expect(follower.takes(3, entered: true))
        #expect(follower.takes(4, entered: false))
        #expect(!follower.takes(4, entered: false))
    }

    // MARK: Window

    @Test func aWindowRemembersTheAgentLastViewed() {
        let scene = SceneModel()
        let session = Self.session(agents: ["a1", "a2"])
        let shown = scene.lastViewedAgent(in: session)
        #expect(shown == nil || shown == Self.agent("a1"), "nothing chosen yet")
        scene.select(.agent(Self.agent("a2")), in: session)
        scene.setFocus(.browser(Self.key.tab), in: session)
        #expect(scene.lastViewedAgent(in: session) == Self.agent("a2"))
        scene.setFocus(.agent(Self.agent("a1")), in: session)
        #expect(scene.lastViewedAgent(in: session) == Self.agent("a1"))
    }

    @Test func aTabsNotesModeLivesAsLongAsItsTab() {
        let scene = SceneModel()
        let store = DaemonStore(connector: NoConnector())
        let model = scene.notesModel(for: Self.key, store: store)
        #expect(scene.notesModel(for: Self.key, store: store) === model)
        scene.projectsChanged([], sessions: [Self.session()])
        #expect(scene.notesModel(for: Self.key, store: store) === model)
        scene.projectsChanged([], sessions: [])
        #expect(scene.notesModels.isEmpty)
    }

    private struct NoConnector: DaemonConnecting {
        func connect() async throws -> any DaemonLink { throw CancellationError() }
    }
}
