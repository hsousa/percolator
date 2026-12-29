import AppKit
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

@MainActor @Observable
private final class SurfaceSource: BrowserTabSource {
    var sessions: [SessionID: Session] = [:]
    @ObservationIgnored var inputs: [[String: String]] = []
    @ObservationIgnored var geometries: [BrowserGeometryParams] = []
    func session(_ id: SessionID) -> Session? { sessions[id] }
    func setBrowserGeometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport {
        geometries.append(params)
        return BrowserViewport(w: params.w, h: params.h, scale: 2)
    }
    func sendBrowserInput(_ params: BrowserInputParams) async throws { inputs.append(params.args) }
    var linkGeneration = 0
    @ObservationIgnored var viewerAttaches: [Bool] = []
    @ObservationIgnored var answers: [BrowserNativeAnswerParams] = []
    func setBrowserViewer(_ tab: BrowserTabID, attached: Bool, surface: BrowserSurface?) async throws { viewerAttaches.append(attached) }
    func answerBrowserNative(_ params: BrowserNativeAnswerParams) async throws { answers.append(params) }
    @ObservationIgnored var viewer: AsyncStream<BrowserViewerKind>.Continuation?
    func browserViewerEvents(for tab: BrowserTabID, surface: BrowserSurface) -> AsyncStream<BrowserViewerKind> {
        let (stream, continuation) = AsyncStream.makeStream(of: BrowserViewerKind.self)
        viewer = continuation
        return stream
    }

    var keys: [[String: String]] { inputs.filter { $0["type"] == "key" } }
    var focus: [String] { inputs.filter { $0["type"] == "focus" }.compactMap { $0["on"] } }
}

/// Key state, visibility and occlusion set by the test, not by the screen (the hosted run may have none in front).
private final class StatedWindow: TestWindow {
    var key = false
    var shown = true
    var occlusion: NSWindow.OcclusionState = .visible
    /// A sheet the window shows (another presentation), as `attachedSheet` reads it.
    var shownSheet: NSWindow?
    override var isKeyWindow: Bool { key }
    override var isVisible: Bool { shown }
    override var occlusionState: NSWindow.OcclusionState { occlusion }
    override var attachedSheet: NSWindow? { shownSheet ?? super.attachedSheet }
}

/// Holds a test's windows until the test (its suite instance) ends.
@MainActor
private final class WindowKeeper {
    var held: [NSWindow] = []
}

/// #323: the surface hosts the tab's context through `CALayerHost`, swaps it without a blank and clears it.
/// An "other" mouse button event (`buttonNumber` = `button`; AppKit's mouseEvent constructor can't set it). Shared with
/// `BrowserRemoteSurfaceViewTests`.
func otherMouseEvent(_ type: CGEventType, button: UInt32) throws -> NSEvent {
    let mouseButton = try #require(CGMouseButton(rawValue: button))
    let cg = try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 20, y: 20), mouseButton: mouseButton))
    let event = try #require(NSEvent(cgEvent: cg))
    #expect(event.buttonNumber == Int(button))
    return event
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserSurfaceViewTests {
    static let host = HostID(rawValue: "h")
    static let key = BrowserTabKey(session: SessionID(host: host, local: "s"), tab: BrowserTabID(host: host, local: "b"))

    private func model(context: UInt32?, agentActive: Bool? = nil) -> (SurfaceSource, BrowserTabModel) {
        let source = SurfaceSource()
        var session = Session(
            id: Self.key.session, projectID: ProjectID(host: Self.host, local: "p"), name: "s", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)
        )
        session.browserTabs = [BrowserTab(id: Self.key.tab, url: "", contextID: context, agentActive: agentActive)]
        source.sessions[session.id] = session
        return (source, BrowserTabModel(key: Self.key, source: source))
    }

    private func setTab(_ source: SurfaceSource, _ tabs: [BrowserTab]?) throws {
        var session = try #require(source.sessions[Self.key.session])
        session.browserTabs = tabs
        source.sessions[session.id] = session
    }

    /// Every window a test makes, held for the whole test: a caller that drops one (`_`) would otherwise lose it at the
    /// next autorelease drain, which a loaded run makes likely, and its surface would leave every window (#690).
    private let windows = WindowKeeper()

    private func window(_ view: NSView, shown: Bool = true) -> StatedWindow {
        let window = StatedWindow(size: NSSize(width: 300, height: 200))
        window.shown = shown
        window.contentView = view
        windows.held.append(window)
        return window
    }

    private func keyEvent(
        _ type: NSEvent.EventType, _ chars: String, code: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
        ))
    }

    /// A started model's surface in a window, first responder, showing context 2.
    private func focusedSurface() async throws -> (SurfaceSource, BrowserTabModel, BrowserSurfaceView, StatedWindow) {
        let (source, model) = model(context: 2)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 2 && source.viewer != nil }
        window.makeFirstResponder(view)
        return (source, model, view, window)
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(150)) }

    /// Fails the test when `condition` doesn't hold before the test's time limit.
    private func waitUntil(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        // A closure literal, so the check runs on the main actor (a sync closure converted to async runs off it).
        if await !waitFor({ condition() }) { Issue.record("waitUntil timed out", sourceLocation: sourceLocation) }
    }

    @Test func aContextIsHostedSwappedAndCleared() async throws {
        try #require(NSClassFromString("CALayerHost") != nil, "macOS ships CALayerHost")
        let (_, model) = model(context: nil)
        let view = BrowserSurfaceView(model: model)
        #expect(view.accessibilityIdentifier() == "browser-host-surface" && view.accessibilityValue() as? String == "empty")
        view.show(context: 5)
        #expect(view.hostedContext == 5 && view.hostedLayerCount == 1 && view.accessibilityValue() as? String == "live")
        view.show(context: 5)
        #expect(view.hostedLayerCount == 1, "same context: nothing swapped")
        view.show(context: 6)
        #expect(view.hostedContext == 6 && view.hostedLayerCount == 2, "the old layer stays under the new one")
        try await Task.sleep(for: BrowserSurfaceView.swapOverlap + .milliseconds(150))
        #expect(view.hostedLayerCount == 1)
        view.show(context: nil)
        #expect(view.hostedContext == nil && view.hostedLayerCount == 0 && view.accessibilityValue() as? String == "empty")
    }

    /// #417: the inspector's surface is the same view over the tab's `.inspector` model, told apart by its id.
    @Test func theInspectorSurfaceHasItsOwnIdentifierAndLabel() {
        let (source, _) = model(context: 5)
        let key = BrowserTabKey(session: Self.key.session, tab: Self.key.tab, surface: .inspector)
        let view = BrowserSurfaceView(model: BrowserTabModel(key: key, source: source))
        #expect(view.accessibilityIdentifier() == "browser-inspector-surface")
        #expect(view.accessibilityLabel() == "Web Inspector")
    }

    @Test func theHostedLayerIsACALayerHostOfTheContextInAFlippedContainer() throws {
        let layerClass: AnyClass = try #require(NSClassFromString("CALayerHost"))
        let (_, model) = model(context: nil)
        let view = BrowserSurfaceView(model: model)
        #expect(!view.isFlipped, "the view itself is not flipped (spike #315)")
        view.show(context: 9)
        let container = try #require(view.layer?.sublayers?.first)
        #expect(container.isGeometryFlipped)
        let hosted = try #require(container.sublayers?.first)
        #expect(hosted.isKind(of: layerClass))
        #expect((hosted.value(forKey: "contextId") as? NSNumber)?.uint32Value == 9)
        #expect(CATransform3DIsIdentity(hosted.transform) && hosted.anchorPoint == .zero && hosted.position == .zero)
    }

    @Test func aSwapBackToAnEarlierContextWithinTheOverlapLeavesOneLayerOfIt() async throws {
        try #require(NSClassFromString("CALayerHost") != nil)
        let (_, model) = model(context: nil)
        let view = BrowserSurfaceView(model: model)
        view.show(context: 1)
        view.show(context: 2)
        view.show(context: 3)
        #expect(view.hostedContext == 3)
        try await Task.sleep(for: BrowserSurfaceView.swapOverlap + .milliseconds(150))
        #expect(view.hostedLayerCount == 1)
        view.show(context: nil)
        #expect(view.hostedLayerCount == 0)
    }

    @Test func theModelsContextReachesTheSurfaceInAWindow() async throws {
        let (source, model) = model(context: 7)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 7 }
        #expect(view.hostedContext == 7)
        try setTab(source, [BrowserTab(id: Self.key.tab, url: "", contextID: nil)])
        try await waitUntil { view.hostedContext == nil }
        #expect(view.hostedContext == nil, "a crash/lost host clears the layer")
        try setTab(source, [BrowserTab(id: Self.key.tab, url: "", contextID: 8)])
        try await waitUntil { view.hostedContext == 8 }
        #expect(view.hostedContext == 8, "a relaunched host's new context is hosted")
        window.contentView = nil
        await model.stop()
    }

    @Test func aRemovedTabClearsTheSurface() async throws {
        let (source, model) = model(context: 4)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 4 }
        try setTab(source, [])
        try await waitUntil { view.hostedContext == nil }
        #expect(view.hostedContext == nil && view.hostedLayerCount == 0)
        window.contentView = nil
        await model.stop()
    }

    @Test func aSurfaceOutOfAWindowFollowsNothing() async throws {
        let (source, model) = model(context: 3)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 3 }
        window.contentView = nil
        try setTab(source, [BrowserTab(id: Self.key.tab, url: "", contextID: 11)])
        try await Task.sleep(for: .milliseconds(200))
        #expect(view.hostedContext == 3, "no window: the observation stopped")
        await model.stop()
    }

    @Test func mouseAndScrollGoToTheModelWithTopLeftPanePoints() async throws {
        let (source, model) = model(context: 2)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 2 }
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 10, y: 150), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        view.mouseDown(with: down)
        #expect(window.firstResponder === view, "a click takes the keyboard")
        try await waitUntil { source.inputs.contains { $0["type"] == "mouse" } }
        let mouse = try #require(source.inputs.first { $0["type"] == "mouse" })
        #expect(mouse["phase"] == "down" && mouse["button"] == nil, "left is the default button")
        #expect(mouse["x"] == "10" && mouse["y"] == "50", "bottom-left 150 in a 200 pt pane = top-left 50")
        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -3, wheel2: 0, wheel3: 0))
        scroll.location = CGPoint(x: 20, y: 20)
        if let event = NSEvent(cgEvent: scroll) { view.scrollWheel(with: event) }
        try await waitUntil { source.inputs.contains { $0["type"] == "scroll" } }
        #expect(source.inputs.contains { $0["type"] == "scroll" })
        window.contentView = nil
        await model.stop()
    }

    /// #374: back (3) and forward (4) go to `onHistory` on the up and never reach the page; buttons past 4 are dropped;
    /// the middle button (2) is still the page's `other`. Without `onHistory` (the inspector surface) they do nothing.
    @Test func mouseBackAndForwardButtonsStepHistoryInsteadOfReachingThePage() async throws {
        let (source, model, view, window) = try await focusedSurface()
        var steps: [BrowserHistoryStep] = []
        view.onHistory = { steps.append($0) }
        for button: UInt32 in [3, 4, 5] {
            let before = steps.count
            view.otherMouseDown(with: try otherMouseEvent(.otherMouseDown, button: button))
            view.otherMouseDragged(with: try otherMouseEvent(.otherMouseDragged, button: button))
            #expect(steps.count == before, "nothing before the up (button \(button))")
            view.otherMouseUp(with: try otherMouseEvent(.otherMouseUp, button: button))
        }
        #expect(steps == [.back, .forward])
        view.otherMouseDown(with: try otherMouseEvent(.otherMouseDown, button: 2))
        try await waitUntil { source.inputs.contains { $0["type"] == "mouse" } }
        let mice = source.inputs.filter { $0["type"] == "mouse" }
        #expect(mice.count == 1 && mice.first?["button"] == "other" && mice.first?["phase"] == "down", "\(mice)")
        // A navigation swipe (SteerMouse's Back/Forward posts these instead of buttons 3/4).
        view.navigationSwipe(deltaX: 1)
        view.navigationSwipe(deltaX: -1)
        view.navigationSwipe(deltaX: 0)
        #expect(steps == [.back, .forward, .back, .forward])
        view.onHistory = nil
        view.otherMouseUp(with: try otherMouseEvent(.otherMouseUp, button: 3))
        view.navigationSwipe(deltaX: 1)
        #expect(steps == [.back, .forward, .back, .forward])
        window.contentView = nil
        await model.stop()
    }

    /// A trackpad magnify event (CG gesture type 29, subtype magnify; CG gesture phase field: began 1, changed 2, ended 4, cancelled 8).
    private func magnifyEvent(_ amount: Double, phaseBits: Int64, at point: CGPoint) throws -> NSEvent {
        let cg = try #require(CGEvent(source: nil))
        cg.type = try #require(CGEventType(rawValue: 29))
        cg.setIntegerValueField(try #require(CGEventField(rawValue: 110)), value: 8)
        cg.setIntegerValueField(try #require(CGEventField(rawValue: 132)), value: phaseBits)
        cg.setDoubleValueField(try #require(CGEventField(rawValue: 113)), value: amount)
        cg.location = point
        return try #require(NSEvent(cgEvent: cg))
    }

    @Test func magnifyGoesToTheModelWithATopLeftPanePoint() async throws {
        let (source, model) = model(context: 2)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 2 }
        let event = try magnifyEvent(0.25, phaseBits: 2, at: CGPoint(x: 20, y: 20))
        #expect(event.type == .magnify && event.magnification == 0.25 && event.phase == .changed)
        view.magnify(with: event)
        try await waitUntil { source.inputs.contains { $0["type"] == "magnify" } }
        let sent = source.inputs.filter { $0["type"] == "magnify" }
        #expect(sent.count == 1 && sent.first?["phase"] == "change" && sent.first?["magnification"] == "0.25", "\(sent)")
        window.contentView = nil
        await model.stop()
    }

    @Test func magnifyWithoutAContextSendsNothing() async throws {
        let (source, model) = model(context: nil)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        view.magnify(with: try magnifyEvent(0.25, phaseBits: 2, at: CGPoint(x: 20, y: 20)))
        try await Task.sleep(for: .milliseconds(200))
        #expect(!source.inputs.contains { $0["type"] == "magnify" })
        window.contentView = nil
        await model.stop()
    }

    @Test func aKeyUpGoesAsAnUp() async throws {
        let (source, model) = model(context: 2)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 2 }
        let key = try #require(NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        ))
        view.keyUp(with: key)
        try await waitUntil { source.inputs.contains { $0["type"] == "key" } }
        let keys = source.inputs.filter { $0["type"] == "key" }
        #expect(keys.count == 1 && keys.first?["phase"] == "up" && keys.first?["code"] == "0")
        window.contentView = nil
        await model.stop()
    }

    @Test func textInputOutsideAKeyPressGoesAsText() async throws {
        let (source, model) = model(context: 2)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 2 }
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.hasMarkedText() && view.markedRange().length == 1)
        view.insertText(NSAttributedString(string: "家"), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.hasMarkedText())
        try await waitUntil { source.inputs.filter { $0["type"] == "text" }.count == 2 }
        let texts = source.inputs.filter { $0["type"] == "text" }
        #expect(texts.count == 2)
        #expect(texts.last?["calls"]?.contains("\"op\":\"insert\"") == true)
        window.contentView = nil
        await model.stop()
    }

    @Test func theSurfaceSendsItsGeometryWhileShownInAVisibleWindow() async throws {
        let (source, model) = model(context: 2)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { !source.geometries.isEmpty }
        let geometry = try #require(source.geometries.last)
        #expect(geometry.tabID == Self.key.tab && geometry.w == 300 && geometry.h == 200)
        #expect(geometry.below == window.windowNumber)
        window.contentView = nil
        await model.stop()
    }

    @Test func noGeometryWhileTheViewIsHiddenOrTheWindowOrderedOutOrCovered() async throws {
        let (source, model) = model(context: 2)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { !source.geometries.isEmpty }
        try await settle()
        let sent = source.geometries.count
        view.isHidden = true
        window.setContentSize(NSSize(width: 320, height: 210))
        try await settle()
        #expect(source.geometries.count == sent, "hidden view")
        window.shown = false
        view.isHidden = false
        window.setContentSize(NSSize(width: 330, height: 220))
        try await settle()
        #expect(source.geometries.count == sent, "window ordered out")
        window.shown = true
        window.occlusion = []
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        try await settle()
        #expect(source.geometries.count == sent, "window fully covered")
        window.occlusion = .visible
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        try await waitUntil { source.geometries.count > sent }
        #expect(source.geometries.last?.w == 330 && source.geometries.last?.h == 220, "shown again: the current size")
        window.contentView = nil
        await model.stop()
    }

    @Test func geometryNeedsAVisibleUncoveredWindowAndAShownView() {
        #expect(BrowserSurfaceView.sendsGeometry(windowVisible: true, occlusion: .visible, viewHidden: false))
        #expect(!BrowserSurfaceView.sendsGeometry(windowVisible: false, occlusion: .visible, viewHidden: false))
        #expect(!BrowserSurfaceView.sendsGeometry(windowVisible: true, occlusion: [], viewHidden: false))
        #expect(!BrowserSurfaceView.sendsGeometry(windowVisible: true, occlusion: .visible, viewHidden: true))
    }

    @Test func thePageHasFocusOnlyAsFirstResponderInAKeyWindow() async throws {
        let (source, model) = model(context: 2)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 2 && source.focus == ["false"] }
        window.makeFirstResponder(view)
        try await settle()
        #expect(source.focus == ["false"], "first responder, window not key")
        window.key = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try await waitUntil { source.focus.last == "true" }
        #expect(source.focus == ["false", "true"], "both")
        window.makeFirstResponder(nil)
        try await waitUntil { source.focus.last == "false" }
        #expect(source.focus == ["false", "true", "false"], "key window, view not first responder")
        window.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        window.makeFirstResponder(view)
        try await settle()
        #expect(source.focus.last == "false")
        window.contentView = nil
        await model.stop()
    }

    @Test func aCommandKeyGoesToThePageAsADownAndAnUp() async throws {
        let (source, model, view, window) = try await focusedSurface()
        let chord = try keyEvent(.keyDown, "k", code: 40, flags: [.command], in: window)
        #expect(view.performKeyEquivalent(with: chord))
        try await waitUntil { source.keys.count == 2 }
        #expect(source.keys.map { $0["phase"] } == ["down", "up"] && source.keys.allSatisfy { $0["code"] == "40" && $0["mods"] == "8" })
        view.keyUp(with: try keyEvent(.keyUp, "k", code: 40, flags: [.command], in: window))
        try await settle()
        #expect(source.keys.count == 2, "a real up after the synthesized one is dropped")
        view.keyUp(with: try keyEvent(.keyUp, "k", code: 40, in: window))
        try await waitUntil { source.keys.count == 3 }
        #expect(source.keys.count == 3, "only once: a later plain up goes")
        window.contentView = nil
        await model.stop()
    }

    /// ⌘ with an editing key carries the command AppKit names; any other chord, and ⌃⌘ + arrow (Focus Region), carries none.
    @Test func aCommandEditingKeyCarriesItsCommand() async throws {
        let (source, model, view, window) = try await focusedSurface()
        let left = "\u{F702}", right = "\u{F703}", up = "\u{F700}"
        let rows: [(String, UInt16, NSEvent.ModifierFlags, String?)] = [
            (left, 123, [.command], "moveToLeftEndOfLine:"),
            (left, 123, [.command, .shift], "moveToLeftEndOfLineAndModifySelection:"),
            (right, 124, [.command], "moveToRightEndOfLine:"),
            (up, 126, [.command, .shift], "moveToBeginningOfDocumentAndModifySelection:"),
            ("\u{7F}", 51, [.command], "deleteToBeginningOfLine:"),
            (left, 123, [.command, .control], nil),
            ("r", 15, [.command], nil),
        ]
        for (index, (chars, code, flags, command)) in rows.enumerated() {
            #expect(view.performKeyEquivalent(with: try keyEvent(.keyDown, chars, code: code, flags: flags, in: window)))
            try await waitUntil { source.keys.count == 2 * (index + 1) }
            let down = source.keys[2 * index]
            #expect(down["phase"] == "down" && down["code"] == "\(code)")
            if let command {
                #expect(down["calls"]?.contains("\"sel\":\"\(command)\"") == true, "\(command): \(down["calls"] ?? "-")")
            } else {
                #expect(down["calls"] == nil, "\(code): \(down["calls"] ?? "-")")
            }
        }
        window.contentView = nil
        await model.stop()
    }

    @Test func aPressAfterAChordKeepsItsOwnUp() async throws {
        let (source, model, view, window) = try await focusedSurface()
        #expect(view.performKeyEquivalent(with: try keyEvent(.keyDown, "k", code: 40, flags: [.command], in: window)))
        view.keyDown(with: try keyEvent(.keyDown, "k", code: 40, in: window))
        view.keyUp(with: try keyEvent(.keyUp, "k", code: 40, in: window))
        try await waitUntil { source.keys.count == 4 }
        #expect(source.keys.map { $0["phase"] } == ["down", "up", "down", "up"], "the never-delivered chord up doesn't eat k's up")
        window.contentView = nil
        await model.stop()
    }

    @Test func keyEquivalentsTheViewLeavesToTheApp() async throws {
        let (source, model, view, window) = try await focusedSurface()
        #expect(!view.performKeyEquivalent(with: try keyEvent(.keyDown, "q", code: 12, flags: [.command], in: window)), "⌘Q")
        #expect(!view.performKeyEquivalent(with: try keyEvent(.keyDown, "k", code: 40, flags: [.control], in: window)), "no ⌘")
        #expect(!view.performKeyEquivalent(with: try keyEvent(.keyUp, "k", code: 40, flags: [.command], in: window)), "not a keyDown")
        window.makeFirstResponder(nil)
        #expect(!view.performKeyEquivalent(with: try keyEvent(.keyDown, "k", code: 40, flags: [.command], in: window)), "not first responder")
        try await settle()
        #expect(source.keys.isEmpty)
        window.contentView = nil
        await model.stop()
    }

    /// #372: ⌃⌘Space opens the system Emoji & Symbols palette, never reaches the page; its stray up is dropped.
    @Test func theEmojiChordOpensTheCharacterPaletteNotThePage() async throws {
        let (source, model, view, window) = try await focusedSurface()
        var opened = 0
        view.characterPalette = { opened += 1 }
        #expect(view.performKeyEquivalent(with: try keyEvent(.keyDown, " ", code: 49, flags: [.control, .command], in: window)))
        #expect(opened == 1)
        view.keyUp(with: try keyEvent(.keyUp, " ", code: 49, flags: [.control, .command], in: window))
        try await settle()
        #expect(source.keys.isEmpty, "neither the chord nor its up reach the page")
        window.contentView = nil
        await model.stop()
    }

    /// #372: the Emoji & Symbols palette takes key, so the page is blurred when its pick arrives: the text goes inside a
    /// momentary focus (a blurred page drops it), and the page is blurred again after.
    @Test func textFromAPanelHoldingKeyGoesInsideAMomentaryFocus() async throws {
        let (source, model, view, window) = try await keyFocusedSurface()
        window.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try await waitUntil { source.focus.last == "false" }
        let before = source.inputs.count
        view.insertText("😂", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil { source.inputs.count == before + 3 }
        let sent = source.inputs.dropFirst(before).map { $0["type"] == "focus" ? "focus:\($0["on"] ?? "")" : ($0["type"] ?? "") }
        #expect(sent == ["focus:true", "text", "focus:false"])
        window.contentView = nil
        await model.stop()
    }

    @Test func otherSpaceChordsStillGoToThePage() async throws {
        let (source, model, view, window) = try await focusedSurface()
        var opened = 0
        view.characterPalette = { opened += 1 }
        #expect(view.performKeyEquivalent(with: try keyEvent(.keyDown, " ", code: 49, flags: [.command], in: window)), "⌘Space")
        #expect(view.performKeyEquivalent(with: try keyEvent(
            .keyDown, " ", code: 49, flags: [.control, .command, .shift], in: window
        )), "⌃⇧⌘Space")
        #expect(view.performKeyEquivalent(with: try keyEvent(.keyDown, "k", code: 40, flags: [.control, .command], in: window)), "⌃⌘K")
        try await waitUntil { source.keys.count == 6 }
        #expect(opened == 0)
        window.makeFirstResponder(nil)
        #expect(!view.performKeyEquivalent(with: try keyEvent(.keyDown, " ", code: 49, flags: [.control, .command], in: window)))
        #expect(opened == 0, "not first responder: the app's")
        window.contentView = nil
        await model.stop()
    }

    @Test func noPageNoKeyEquivalent() async throws {
        let (_, model) = model(context: nil)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        window.makeFirstResponder(view)
        #expect(!view.performKeyEquivalent(with: try keyEvent(.keyDown, "k", code: 40, flags: [.command], in: window)))
        window.contentView = nil
        await model.stop()
    }

    private func flagsChanged(_ code: UInt16, _ flags: NSEvent.ModifierFlags, in window: NSWindow) throws -> NSEvent {
        try keyEvent(.flagsChanged, "", code: code, flags: flags, in: window)
    }

    private func phaseCodeMods(_ keys: [[String: String]]) -> [[String?]] { keys.map { [$0["phase"], $0["code"], $0["mods"]] } }

    /// `focusedSurface` in a key window, the page focused (where AppKit delivers `flagsChanged`).
    private func keyFocusedSurface() async throws -> (SurfaceSource, BrowserTabModel, BrowserSurfaceView, StatedWindow) {
        let (source, model, view, window) = try await focusedSurface()
        window.key = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try await waitUntil { source.focus.last == "true" }
        try await settle()
        return (source, model, view, window)
    }

    /// #373: a modifier pressed or let go alone reaches the page as its key (Fn has no host key).
    @Test func modifierKeysAloneGoToThePage() async throws {
        let (source, model, view, window) = try await keyFocusedSurface()
        view.flagsChanged(with: try flagsChanged(0x38, .shift, in: window))
        view.flagsChanged(with: try flagsChanged(0x37, [.shift, .command], in: window))
        view.flagsChanged(with: try flagsChanged(0x37, .shift, in: window))
        view.flagsChanged(with: try flagsChanged(0x38, [], in: window))
        view.flagsChanged(with: try flagsChanged(0x3F, .function, in: window))
        try await waitUntil { source.keys.count == 4 }
        try await settle()
        #expect(phaseCodeMods(source.keys) == [["down", "56", "1"], ["down", "55", "9"], ["up", "55", "1"], ["up", "56", nil]])
        window.contentView = nil
        await model.stop()
    }

    /// #373: the page never keeps a modifier the person let go elsewhere: losing the keyboard lets go of each one still
    /// held (Caps Lock stays on), before the blur, once.
    @Test func heldModifiersAreLetGoWhenThePageLosesTheKeyboard() async throws {
        let (source, model, view, window) = try await keyFocusedSurface()
        view.flagsChanged(with: try flagsChanged(0x38, .shift, in: window))
        view.flagsChanged(with: try flagsChanged(0x3A, [.shift, .option], in: window))
        view.flagsChanged(with: try flagsChanged(0x39, [.shift, .option, .capsLock], in: window))
        try await waitUntil { source.keys.count == 3 }
        window.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try await waitUntil { source.focus.last == "false" }
        let tail = source.inputs.suffix(3)
        #expect(phaseCodeMods(Array(tail.prefix(2))) == [["up", "58", "17"], ["up", "56", "16"]], "⌥ then ⇧, Caps Lock still on")
        #expect(tail.last?["type"] == "focus", "then the blur")
        window.makeFirstResponder(nil)
        try await settle()
        #expect(source.keys.count == 5, "let go once")
        window.contentView = nil
        await model.stop()
    }

    @Test func heldModifiersAreLetGoWhenTheSurfaceLeavesItsWindow() async throws {
        let (source, model, view, window) = try await keyFocusedSurface()
        view.flagsChanged(with: try flagsChanged(0x3B, .control, in: window))
        try await waitUntil { source.keys.count == 1 }
        try await settle()
        #expect(source.keys.count == 1, "held while the page has the keyboard")
        window.contentView = nil
        try await waitUntil { source.keys.count == 2 }
        #expect(phaseCodeMods(source.keys) == [["down", "59", "2"], ["up", "59", nil]])
        #expect(source.focus.last == "false", "then the blur")
        await model.stop()
    }

    @Test func aPlainKeyDownIsOneKeyWithItsTextInputCalls() async throws {
        let (source, model, view, window) = try await focusedSurface()
        view.keyDown(with: try keyEvent(.keyDown, "a", code: 0, in: window))
        try await waitUntil { !source.keys.isEmpty }
        try await settle()
        let keys = source.keys
        #expect(keys.count == 1 && keys.first?["phase"] == "down" && keys.first?["code"] == "0")
        #expect(keys.first?["calls"]?.contains("\"op\":\"insert\"") == true && keys.first?["calls"]?.contains("\"s\":\"a\"") == true)
        #expect(!source.inputs.contains { $0["type"] == "text" }, "calls ride the key, no separate text")
        window.contentView = nil
        await model.stop()
    }

    @Test func aRefedKeyGoesToTheMenuNeverBackToThePage() async throws {
        let (source, model, view, window) = try await focusedSurface()
        var refed: [NSEvent] = []
        view.menuKeyEquivalent = { event in
            refed.append(event)
            return false
        }
        source.viewer?.yield(.keyUnhandled(BrowserHostKeyUnhandled(code: 40, chars: "k", mods: 8)))
        try await waitUntil { !refed.isEmpty }
        let event = try #require(refed.first)
        #expect(event.keyCode == 40 && event.charactersIgnoringModifiers == "k" && event.modifierFlags.contains(.command))
        #expect(event.windowNumber == window.windowNumber)
        try await settle()
        #expect(source.keys.isEmpty, "nothing sent back to the page")
        window.contentView = nil
        await model.stop()
    }

    @Test func theRealMainMenuPathSendsNothingBack() async throws {
        let (source, model, _, window) = try await focusedSurface()
        // An unbound chord (⌃⌥⌘§): the main menu takes nothing, and the view is never asked again.
        source.viewer?.yield(.keyUnhandled(BrowserHostKeyUnhandled(code: 10, chars: "§", mods: 14)))
        try await settle()
        #expect(source.keys.isEmpty)
        window.contentView = nil
        await model.stop()
    }

    @Test func onlyTheFocusedViewBlursASharedTabWhenItLeavesItsWindow() async throws {
        let (source, model) = model(context: 2)
        model.start()
        let focused = BrowserSurfaceView(model: model), other = BrowserSurfaceView(model: model)
        let focusedWindow = window(focused)
        let otherWindow = window(other)
        try await waitUntil { focused.hostedContext == 2 && other.hostedContext == 2 }
        focusedWindow.key = true
        focusedWindow.makeFirstResponder(focused)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: focusedWindow)
        try await waitUntil { source.focus.last == "true" }
        otherWindow.contentView = nil
        try await settle()
        #expect(source.focus.last == "true", "the other window's pane leaving keeps the page focused")
        focusedWindow.contentView = nil
        try await waitUntil { source.focus.last == "false" }
        #expect(source.focus.last == "false", "the focused pane leaving blurs it")
        await model.stop()
    }

    @Test func theLastFocusedViewOfASharedTabGetsTheRefedKeys() async throws {
        let (source, model) = model(context: 2)
        model.start()
        let first = BrowserSurfaceView(model: model), second = BrowserSurfaceView(model: model)
        var refedBy: [String] = []
        first.menuKeyEquivalent = { _ in
            refedBy.append("first")
            return false
        }
        second.menuKeyEquivalent = { _ in
            refedBy.append("second")
            return false
        }
        let firstWindow = window(first)
        let secondWindow = window(second)
        try await waitUntil { first.hostedContext == 2 && second.hostedContext == 2 }
        let unhandled = BrowserViewerKind.keyUnhandled(BrowserHostKeyUnhandled(code: 40, chars: "k", mods: 8))
        source.viewer?.yield(unhandled)
        try await waitUntil { refedBy == ["second"] }
        #expect(refedBy == ["second"], "the last attached view")
        secondWindow.contentView = nil
        firstWindow.key = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: firstWindow)
        source.viewer?.yield(unhandled)
        try await waitUntil { refedBy.count == 2 }
        #expect(refedBy == ["second", "first"], "the remaining window took it back when it became key")
        secondWindow.contentView = second
        try await settle()
        firstWindow.makeFirstResponder(first)
        source.viewer?.yield(unhandled)
        try await waitUntil { refedBy.count == 3 }
        #expect(refedBy.last == "first", "becoming first responder takes it too")
        firstWindow.contentView = nil
        secondWindow.contentView = nil
        await model.stop()
    }

    // MARK: Native UI (#344)

    private static let menu = BrowserMenu(id: 7, kind: .context, x: 10, y: 20,
                                          items: [BrowserMenuItem(title: "Back"), BrowserMenuItem(title: "Reload")])
    private static let permission = BrowserPermission(id: 8, origin: "https://a.test", kinds: ["camera"])

    @Test func aContextMenuPopsUpAtTheClickAndAnswersTheChosenItem() async throws {
        let (source, model, view, _) = try await focusedSurface()
        var shown: (titles: [String], ids: [String], point: NSPoint)?
        view.nativeSeams.popUp = { menu, _, point, _ in
            shown = (menu.items.map(\.title), menu.items.map { $0.accessibilityIdentifier() }, point)
            menu.performActionForItem(at: 1)
        }
        source.viewer?.yield(.menu(Self.menu))
        try await waitUntil { source.answers.count == 1 }
        #expect(shown?.titles == ["Back", "Reload"] && shown?.ids == ["browser-native-menu-item-0", "browser-native-menu-item-1"])
        #expect(shown?.point == NSPoint(x: 10, y: view.bounds.height - 20))
        #expect(source.answers == [BrowserNativeAnswerParams(tabID: Self.key.tab, id: 7, answer: .index(1))])
        #expect(model.pendingNativeUI == nil && view.nativeShownID == nil)
        await model.stop()
    }

    @Test func aDismissedMenuAnswersMinusOne() async throws {
        let (source, model, view, _) = try await focusedSurface()
        view.nativeSeams.popUp = { _, _, _, _ in }
        source.viewer?.yield(.menu(Self.menu))
        try await waitUntil { source.answers.count == 1 }
        #expect(source.answers.first?.answer == .index(-1))
        await model.stop()
    }

    /// #1617: the app's rows sit under Copy Link; the page hears its menu was dismissed, before the row runs.
    @Test func theAppsLinkRowsDismissThePagesMenu() async throws {
        let (source, model, view, _) = try await focusedSurface()
        var asked: [String] = [], ran = 0, titles: [String] = []
        view.linkItems = { link in
            asked.append(link)
            return [BrowserLinkMenuItem(id: "row", title: "Start Session on #1…") { ran += 1 }]
        }
        view.nativeSeams.copy = { _ in Issue.record("nothing is copied") }
        view.nativeSeams.popUp = { menu, _, _, _ in
            titles = menu.items.map(\.title)
            menu.performActionForItem(at: 2)
        }
        source.viewer?.yield(.menu(BrowserMenu(id: 7, kind: .context, x: 1, y: 1, items: [
            BrowserMenuItem(title: "Open"), BrowserMenuItem(title: "Copy Link", copy: "https://a.test/x"), BrowserMenuItem(title: "Reload"),
        ])))
        try await waitUntil { source.answers.count == 1 }
        #expect(asked == ["https://a.test/x"] && titles == ["Open", "Copy Link", "Start Session on #1…", "Reload"])
        #expect(source.answers.map(\.answer) == [.index(-1)] && ran == 1)
        // A menu with no link, and a page's <select>, get none.
        view.nativeSeams.popUp = { menu, _, _, _ in titles = menu.items.map(\.title) }
        source.viewer?.yield(.menu(Self.menu))
        try await waitUntil { source.answers.count == 2 }
        #expect(asked.count == 1 && titles == ["Back", "Reload"])
        await model.stop()
    }

    @Test func aSelectShowsDisabledItemsSeparatorsAndItsSelectionOnTheElement() async throws {
        let (source, model, view, _) = try await focusedSurface()
        let select = BrowserMenu(id: 9, kind: .select, x: 20, y: 30, w: 160, h: 22, fontSize: 13, selected: 2, items: [
            BrowserMenuItem(title: "A"), BrowserMenuItem(title: "", enabled: false, separator: true),
            BrowserMenuItem(title: "B", checked: true), BrowserMenuItem(title: "C", enabled: false),
        ])
        var menuShown: NSMenu?
        var positioning: NSMenuItem?
        var point: NSPoint?
        view.nativeSeams.popUp = { menu, item, at, _ in
            menuShown = menu
            positioning = item
            point = at
            menu.performActionForItem(at: 3)  // the disabled one: AppKit performs nothing for it
            menu.performActionForItem(at: 2)
        }
        source.viewer?.yield(.menu(select))
        try await waitUntil { source.answers.count == 1 }
        let menu = try #require(menuShown)
        #expect(menu.items.map(\.isSeparatorItem) == [false, true, false, false])
        #expect(menu.items.map(\.isEnabled) == [true, false, true, false] && !menu.autoenablesItems)
        #expect(menu.items[2].state == .on && menu.items[0].state == .off)
        #expect(positioning === menu.items[2] && positioning?.tag == 2)
        #expect(menu.font?.pointSize == 13 && menu.minimumWidth == 160)
        #expect(point == NSPoint(x: 20, y: view.bounds.height - 30))
        #expect(source.answers.map(\.answer) == [.index(2)], "the item's index in the page's list, separators counted")
        await model.stop()
    }

    @Test func aMenuReplacedWhileOpenIsClosedWithoutItsOwnAnswerAndTheNewOneShown() async throws {
        let (source, model, view, _) = try await focusedSurface()
        let second = BrowserMenu(id: 10, kind: .context, x: 1, y: 1, items: [BrowserMenuItem(title: "Copy"), BrowserMenuItem(title: "Paste")])
        var popUps = 0
        view.nativeSeams.popUp = { menu, _, _, _ in
            popUps += 1
            if popUps == 1 {
                // The page replaces the menu while it tracks (a nested run loop, as AppKit's own tracking): the surface
                // still receives states and takes the open menu down.
                source.viewer?.yield(.menu(second))
                let deadline = Date().addingTimeInterval(1)
                while view.nativeShownID != nil, Date() < deadline {
                    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
                }
                #expect(view.nativeShownID == nil && model.pendingNativeUI?.id == 10, "taken down while it tracks")
            } else {
                menu.performActionForItem(at: 1)
            }
        }
        source.viewer?.yield(.menu(Self.menu))
        try await waitUntil { source.answers.count == 2 }
        try await settle()
        #expect(popUps == 2, "the new menu shows once the old one closed, never nested in it")
        #expect(source.answers.map(\.id) == [7, 10] && source.answers.map(\.answer) == [.dismiss, .index(1)],
                "the model refused (dismissed) the replaced menu once; the closed menu answered nothing of its own")
        await model.stop()
    }

    @Test func aCancelledFileChooserIsTakenDownWithoutAnAnswer() async throws {
        let (source, model, view, _) = try await focusedSurface()
        var completion: ((NSApplication.ModalResponse) -> Void)?
        var panel: NSSavePanel?
        view.nativeSeams.beginPanel = { shownPanel, _, done in
            panel = shownPanel
            completion = done
        }
        source.viewer?.yield(.fileChooser(BrowserFileChooser(id: 3, mode: .multiple, extensions: ["png"])))
        try await waitUntil { completion != nil }
        #expect((panel as? NSOpenPanel)?.allowsMultipleSelection == true && panel?.identifier?.rawValue == BrowserNativeIDs.filePanel)
        #expect(panel?.allowedContentTypes == [.png])
        source.viewer?.yield(.nativeCancelled(3))
        try await waitUntil { model.pendingNativeUI == nil && view.nativeShownID == nil }
        #expect(view.nativeShownID == nil)
        completion?(.OK)  // a late completion of the taken-down panel
        try await settle()
        #expect(source.answers.isEmpty)
        await model.stop()
    }

    @Test func aCancelledFileChooserPanelAnswersNoPaths() async throws {
        let (source, model, view, _) = try await focusedSurface()
        view.nativeSeams.beginPanel = { _, _, done in done(.cancel) }
        source.viewer?.yield(.fileChooser(BrowserFileChooser(id: 4, mode: .open)))
        try await waitUntil { source.answers.count == 1 }
        #expect(source.answers.first?.answer == .paths([]))
        await model.stop()
    }

    @Test func aSaveChooserIsASavePanelWithTheSuggestedName() async throws {
        let (source, model, view, _) = try await focusedSurface()
        var shown: NSSavePanel?
        view.nativeSeams.beginPanel = { panel, _, done in
            shown = panel
            done(.abort)
        }
        source.viewer?.yield(.fileChooser(BrowserFileChooser(id: 5, mode: .save, title: "Export", defaultName: "a.txt")))
        try await waitUntil { source.answers.count == 1 }
        let panel = try #require(shown)
        #expect(!(panel is NSOpenPanel) && panel.nameFieldStringValue == "a.txt" && panel.message == "Export")
        #expect(source.answers.first?.answer == .paths([]))
        await model.stop()
    }

    @Test func thePermissionSheetAnswersAllowOrDeny() async throws {
        let (source, model, view, _) = try await focusedSurface()
        var responses: [NSApplication.ModalResponse] = [.alertSecondButtonReturn, .alertFirstButtonReturn]
        var sheets: [String?] = []
        view.nativeSeams.beginAlert = { alert, _, done in
            sheets.append(alert.window.identifier?.rawValue)
            done(responses.removeFirst())
        }
        source.viewer?.yield(.permission(BrowserPermission(id: 5, origin: "https://a.test", kinds: ["camera"])))
        try await waitUntil { source.answers.count == 1 }
        source.viewer?.yield(.permission(BrowserPermission(id: 6, origin: "https://a.test", kinds: ["camera"])))
        try await waitUntil { source.answers.count == 2 }
        #expect(source.answers.map(\.answer) == [.allow(true), .allow(false)])
        #expect(sheets == [BrowserNativeIDs.permissionSheet, BrowserNativeIDs.permissionSheet])
        await model.stop()
    }

    @Test func aSheetAnswersExactlyOnce() async throws {
        let (source, model, view, _) = try await focusedSurface()
        view.nativeSeams.beginAlert = { _, _, done in
            done(.alertSecondButtonReturn)
            done(.alertFirstButtonReturn)
        }
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { source.answers.count == 1 }
        try await settle()
        #expect(source.answers.map(\.answer) == [.allow(true)])
        await model.stop()
    }

    @Test func aMenuReplacingASheetTakesItDownAndALateCompletionAnswersNothing() async throws {
        let (source, model, view, _) = try await focusedSurface()
        var completion: ((NSApplication.ModalResponse) -> Void)?
        view.nativeSeams.beginAlert = { _, _, done in completion = done }
        view.nativeSeams.popUp = { menu, _, _, _ in menu.performActionForItem(at: 0) }
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { completion != nil }
        source.viewer?.yield(.menu(Self.menu))
        try await waitUntil { source.answers.count == 2 }
        completion?(.alertSecondButtonReturn)
        try await settle()
        #expect(source.answers.map(\.id) == [8, 7] && source.answers.map(\.answer) == [.dismiss, .index(0)],
                "the model dismissed (never denied) the replaced request; the sheet's late Allow went nowhere")
        await model.stop()
    }

    @Test func onlyTheOwningSurfacePresents() async throws {
        let (source, model, first, _) = try await focusedSurface()
        let second = BrowserSurfaceView(model: model)
        let other = window(second)
        other.makeFirstResponder(second)  // claims the tab's native UI
        var popped: [ObjectIdentifier] = []
        first.nativeSeams.popUp = { _, _, _, view in popped.append(ObjectIdentifier(view)) }
        second.nativeSeams.popUp = { _, _, _, view in popped.append(ObjectIdentifier(view)) }
        source.viewer?.yield(.menu(Self.menu))
        try await waitUntil { source.answers.count == 1 }
        #expect(popped == [ObjectIdentifier(second)])
        other.contentView = nil
        await model.stop()
    }

    @Test func leavingTheWindowTakesTheUIDown() async throws {
        let (source, model, view, window) = try await focusedSurface()
        var completion: ((NSApplication.ModalResponse) -> Void)?
        view.nativeSeams.beginAlert = { _, _, done in completion = done }
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { completion != nil }
        window.contentView = NSView()
        #expect(view.nativeShownID == nil && model.nativeOwner == nil, "no other surface of the tab to take it")
        completion?(.alertSecondButtonReturn)
        try await settle()
        #expect(source.answers.isEmpty, "the detach cancels it daemon-side; a late completion answers nothing")
        await model.stop()
    }

    @Test func theSurfaceKeepsFollowingItsModelWhileAMenuIsOpen() async throws {
        let (source, model, view, _) = try await focusedSurface()
        var followed = false
        view.nativeSeams.popUp = { _, _, _, _ in
            try? self.setTab(source, [BrowserTab(id: Self.key.tab, url: "", contextID: 3)])
            let deadline = Date().addingTimeInterval(1)
            while view.hostedContext != 3, Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            followed = view.hostedContext == 3
        }
        source.viewer?.yield(.menu(Self.menu))
        try await waitUntil { source.answers.count == 1 }
        #expect(followed, "a new context shows while the menu tracks")
        await model.stop()
    }

    @Test func thePermissionSheetsEscapeMonitorDeniesAndIsRemovedOnce() async throws {
        let (source, model, view, window) = try await focusedSurface()
        var handlers: [BrowserNativePresenter.Seams.KeyHandler] = []
        var removed: [Int] = []
        var ended: [(parent: NSWindow, sheet: NSWindow, code: NSApplication.ModalResponse)] = []
        var completion: BrowserNativePresenter.Seams.Done?
        var sheet: NSWindow?
        view.nativeSeams.addKeyMonitor = { handler in
            handlers.append(handler)
            return handlers.count
        }
        view.nativeSeams.removeKeyMonitor = { token in removed.append(token as? Int ?? -1) }
        view.nativeSeams.beginAlert = { alert, _, done in
            sheet = alert.window
            completion = done
        }
        view.nativeSeams.endSheet = { parent, endedSheet, code in
            ended.append((parent, endedSheet, code))
            completion?(code)  // as AppKit: the sheet's completion follows
        }
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { completion != nil }
        let handler = try #require(handlers.first)
        #expect(handlers.count == 1 && removed.isEmpty)
        #expect(!handler(53, [], window), "Escape in the window under the sheet passes")
        #expect(!handler(36, [], sheet), "Return is the default button's own")
        #expect(handler(53, [], sheet))
        #expect(ended.count == 1 && ended.first?.parent === window && ended.first?.sheet === sheet
                && ended.first?.code == .alertFirstButtonReturn)
        try await waitUntil { source.answers.count == 1 }
        #expect(source.answers.map(\.answer) == [.allow(false)] && removed == [1])
        await model.stop()
    }

    @Test func aTakenDownPermissionSheetEndsAndRemovesItsMonitorOnce() async throws {
        let (source, model, view, window) = try await focusedSurface()
        var removed: [Int] = []
        var ended: [(parent: NSWindow, code: NSApplication.ModalResponse)] = []
        var completion: BrowserNativePresenter.Seams.Done?
        view.nativeSeams.addKeyMonitor = { _ in 7 }
        view.nativeSeams.removeKeyMonitor = { token in removed.append(token as? Int ?? -1) }
        view.nativeSeams.beginAlert = { _, _, done in completion = done }
        view.nativeSeams.endSheet = { parent, _, code in ended.append((parent, code)) }
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { completion != nil }
        source.viewer?.yield(.nativeCancelled(Self.permission.id))
        try await waitUntil { view.nativeShownID == nil }
        #expect(removed == [7] && ended.count == 1 && ended.first?.parent === window && ended.first?.code == .abort)
        completion?(.abort)  // AppKit's completion for the abort
        try await settle()
        #expect(removed == [7] && source.answers.isEmpty)
        await model.stop()
    }

    @Test func aWindowAlreadyShowingASheetRefusesAtOnce() async throws {
        let (source, model, view, window) = try await focusedSurface()
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        window.shownSheet = other
        var shown = 0
        view.nativeSeams.beginAlert = { _, _, _ in shown += 1 }
        view.nativeSeams.beginPanel = { _, _, _ in shown += 1 }
        view.nativeSeams.popUp = { _, _, _, _ in shown += 1 }
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { source.answers.count == 1 }
        source.viewer?.yield(.fileChooser(BrowserFileChooser(id: 12, mode: .open)))
        try await waitUntil { source.answers.count == 2 }
        #expect(shown == 0 && source.answers.map(\.answer) == [.dismiss, .dismiss], "dismissed, never denied or queued behind it")
        window.shownSheet = nil
        await model.stop()
    }

    @Test func aSurfaceClaimingTheTabTakesThePreviousOwnersSheetDown() async throws {
        let (source, model, first, _) = try await focusedSurface()
        var firstDone: BrowserNativePresenter.Seams.Done?
        var secondDone: BrowserNativePresenter.Seams.Done?
        var firstEnded: [NSApplication.ModalResponse] = []
        first.nativeSeams.beginAlert = { _, _, done in firstDone = done }
        first.nativeSeams.endSheet = { _, _, code in firstEnded.append(code) }
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { firstDone != nil }
        let second = BrowserSurfaceView(model: model)
        second.nativeSeams.beginAlert = { _, _, done in secondDone = done }
        let other = window(second)  // attaching claims the tab's native UI
        try await waitUntil { secondDone != nil }
        #expect(first.nativeShownID == nil && second.nativeShownID == Self.permission.id && firstEnded == [.abort])
        firstDone?(.alertSecondButtonReturn)  // the taken-down sheet's late completion
        try await settle()
        #expect(source.answers.isEmpty)
        secondDone?(.alertSecondButtonReturn)
        try await waitUntil { source.answers.count == 1 }
        #expect(source.answers.map(\.answer) == [.allow(true)])
        other.contentView = nil
        await model.stop()
    }

    @Test func theOwnerLeavingItsWindowHandsTheRequestToAnotherSurface() async throws {
        let (source, model, first, _) = try await focusedSurface()
        var firstDone: BrowserNativePresenter.Seams.Done?
        var secondShown = false
        first.nativeSeams.beginAlert = { _, _, done in firstDone = done }
        let second = BrowserSurfaceView(model: model)
        second.nativeSeams.beginAlert = { _, _, _ in secondShown = true }
        let other = window(second)  // the owner now
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { secondShown }
        #expect(firstDone == nil)
        other.contentView = nil  // hands over synchronously (`viewWillMove(toWindow: nil)`): nothing to wait for
        #expect(firstDone != nil)
        #expect(model.nativeOwner == ObjectIdentifier(first) && first.nativeShownID == Self.permission.id)
        firstDone?(.alertFirstButtonReturn)
        try await waitUntil { source.answers.count == 1 }
        #expect(source.answers.map(\.answer) == [.allow(false)])
        await model.stop()
    }

    @Test func aRequestWithNoWindowToShowInIsRefusedNotLeftHanging() async throws {
        let (source, model) = model(context: 2)
        model.start()
        try await waitUntil { source.viewer != nil }
        let loose = NSView()
        let presenter = BrowserNativePresenter(model: model, view: loose)
        var shown = 0
        presenter.seams.beginAlert = { _, _, _ in shown += 1 }
        presenter.seams.beginPanel = { _, _, _ in shown += 1 }
        presenter.seams.popUp = { _, _, _, _ in shown += 1 }
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { model.pendingNativeUI != nil }
        presenter.update(model.pendingNativeUI, owns: true)
        try await waitUntil { source.answers.count == 1 }
        source.viewer?.yield(.fileChooser(BrowserFileChooser(id: 11, mode: .open)))
        try await waitUntil { model.pendingNativeUI != nil }
        presenter.update(model.pendingNativeUI, owns: true)
        try await waitUntil { source.answers.count == 2 }
        #expect(shown == 0 && presenter.shownID == nil)
        #expect(source.answers.map(\.answer) == [.dismiss, .dismiss], "no window: dismissed, never denied")
        presenter.update(nil, owns: true)
        #expect(source.answers.count == 2)
        await model.stop()
    }

    @Test func aSurfaceThatDoesNotOwnTheUIShowsNothingAndAnswersNothing() async throws {
        let (source, model) = model(context: 2)
        model.start()
        try await waitUntil { source.viewer != nil }
        let presenter = BrowserNativePresenter(model: model, view: NSView())
        source.viewer?.yield(.permission(Self.permission))
        try await waitUntil { model.pendingNativeUI != nil }
        presenter.update(model.pendingNativeUI, owns: false)
        try await settle()
        #expect(source.answers.isEmpty && presenter.shownID == nil && model.pendingNativeUI != nil)
        await model.stop()
    }

    @Test func aMissingLayerHostClassLeavesTheSurfaceEmpty() {
        let (_, model) = model(context: nil)
        let view = BrowserSurfaceView(model: model, layerClassName: "PercolatorNoSuchLayerClass")
        view.show(context: 5)
        #expect(view.hostedContext == nil && view.hostedLayerCount == 0 && view.accessibilityValue() as? String == "empty")
    }
}
