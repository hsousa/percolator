import AppKit
import Observation
import PercolatorClient
import PercolatorProtocol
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
    @ObservationIgnored var viewer: AsyncStream<BrowserViewerKind>.Continuation?
    func browserViewerEvents(for tab: BrowserTabID) -> AsyncStream<BrowserViewerKind> {
        let (stream, continuation) = AsyncStream.makeStream(of: BrowserViewerKind.self)
        viewer = continuation
        return stream
    }

    var keys: [[String: String]] { inputs.filter { $0["type"] == "key" } }
    var focus: [String] { inputs.filter { $0["type"] == "focus" }.compactMap { $0["on"] } }
}

/// Key state, visibility and occlusion set by the test, not by the screen (the hosted run may have none in front).
private final class TestWindow: NSWindow {
    var key = false
    var shown = true
    var occlusion: NSWindow.OcclusionState = .visible
    override var isKeyWindow: Bool { key }
    override var isVisible: Bool { shown }
    override var occlusionState: NSWindow.OcclusionState { occlusion }
}

/// #323: the surface hosts the tab's context through `CALayerHost`, swaps it without a blank and clears it.
@MainActor @Suite struct BrowserSurfaceViewTests {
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

    private func window(_ view: NSView, shown: Bool = true) -> TestWindow {
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.shown = shown
        window.contentView = view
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
    private func focusedSurface() async throws -> (SurfaceSource, BrowserTabModel, BrowserSurfaceView, TestWindow) {
        let (source, model) = model(context: 2)
        model.start()
        let view = BrowserSurfaceView(model: model)
        let window = window(view)
        try await waitUntil { view.hostedContext == 2 }
        window.makeFirstResponder(view)
        return (source, model, view, window)
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(150)) }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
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

    @Test func keysAndModifierOnlyEvents() async throws {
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
        let flags = try #require(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: [.shift], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56
        ))
        view.flagsChanged(with: flags)
        try await waitUntil { source.inputs.contains { $0["type"] == "key" } }
        let keys = source.inputs.filter { $0["type"] == "key" }
        #expect(keys.count == 1 && keys.first?["phase"] == "up" && keys.first?["code"] == "0", "flagsChanged sends nothing")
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

    @Test func aMissingLayerHostClassLeavesTheSurfaceEmpty() {
        let (_, model) = model(context: nil)
        let view = BrowserSurfaceView(model: model, layerClassName: "PercolatorNoSuchLayerClass")
        view.show(context: 5)
        #expect(view.hostedContext == nil && view.hostedLayerCount == 0 && view.accessibilityValue() as? String == "empty")
    }
}
