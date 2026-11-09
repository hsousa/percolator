#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorInputLayerTests {
    static let attached = SimulatorAttached(udid: "u", streamID: 1, width: 100, height: 200, orientationDegrees: 0, ringName: "/r")

    @Test func theLayerLiesOnlyOverAShownUncoveredPicture() {
        let ring = SimulatorStream.Mode.ring(name: "/r", generation: 1)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: ring, attachment: Self.attached) == CGSize(width: 100, height: 200))
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: .lane(streamID: 1), attachment: Self.attached) != nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .fused, mode: ring, attachment: Self.attached) == nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: .waiting, attachment: Self.attached) == nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: .noPicture, attachment: Self.attached) == nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: ring, attachment: nil) == nil)
        let sizeless = SimulatorAttached(udid: "u", streamID: 1, width: 0, height: 0, orientationDegrees: 0, ringName: nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: ring, attachment: sizeless) == nil)
    }

    /// The picture is drawn upright (the device group turns it); the touch layer maps with the device state's degrees.
    @Test(arguments: [0, 90, 180, 270])
    func ringAndLanePicturesAreUprightAndTheTouchLayerTakesTheDeviceStatesDegrees(_ degrees: Int) {
        let state = SimulatorDeviceState(udid: "u", status: .running, capabilities: ["hid"], orientationDegrees: degrees)
        #expect(SimulatorSurfaceModel.picture(mode: .ring(name: "/r", generation: 3)) == .ring(name: "/r", generation: 3))
        #expect(SimulatorSurfaceModel.picture(mode: .lane(streamID: 1)) == .lane)
        #expect(SimulatorSurfaceModel.pictureDegrees(state) == degrees)
        #expect(SimulatorSurfaceModel.picture(mode: .waiting) == .none)
        #expect(SimulatorSurfaceModel.pictureDegrees(nil) == 0)
    }

    /// The rotated picture view and the touch mapping put the picture in the same rect: a tap lands where it is drawn.
    @Test(arguments: [0, 90, 180, 270])
    func thePictureViewAndTheTouchMappingAgreeOnThePicturesRect(_ degrees: Int) {
        let pixels = CGSize(width: 1206, height: 2622)
        let content = CALayer()
        let host = RotatedLayerHostView(content: content)
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        host.degrees = degrees
        host.layout()
        // `contentsGravity = .resizeAspect` inside the content layer's (turned) bounds.
        let bounds = content.bounds
        let scale = min(bounds.width / pixels.width, bounds.height / pixels.height)
        let fitted = CGRect(x: (bounds.width - pixels.width * scale) / 2, y: (bounds.height - pixels.height * scale) / 2,
                            width: pixels.width * scale, height: pixels.height * scale)
        let drawn = content.convert(fitted, to: host.layer)
        let mapped = SimulatorInputMapping.contentRect(viewSize: host.bounds.size, pixelSize: pixels, orientationDegrees: degrees)
        #expect(abs(drawn.width - mapped.width) < 0.5 && abs(drawn.height - mapped.height) < 0.5)
        #expect(abs(drawn.midX - mapped.midX) < 0.5 && abs(drawn.midY - mapped.midY) < 0.5)
        if degrees == 90 || degrees == 270 { #expect(mapped.width > mapped.height) }
    }

    final class Touches { var values: [SimulatorTouch] = [] }

    /// A 100 x 200 view showing a 100 x 200 picture, inside a window (events carry window coordinates, y up).
    private func makeView(enabled: Bool = true) -> (SimulatorInputView, NSWindow, Touches) {
        let touches = Touches()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 200), styleMask: .borderless, backing: .buffered, defer: true)
        let view = SimulatorInputView(frame: NSRect(x: 0, y: 0, width: 100, height: 200))
        window.contentView = view
        view.pixelSize = CGSize(width: 100, height: 200)
        view.isEnabled = enabled
        view.send = { touches.values.append($0) }
        return (view, window, touches)
    }

    private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func aClickAndDragMapTopLeftAndClampAtTheEdge() throws {
        let (view, window, touches) = makeView()
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))     // y up: 50 pt from the top
        view.mouseDragged(with: mouse(.leftMouseDragged, -40, 300, in: window))
        view.mouseUp(with: mouse(.leftMouseUp, -40, 300, in: window))
        #expect(touches.values.map(\.phase) == [.down, .move, .up])
        let down = try #require(touches.values.first)
        #expect(abs(down.x - 0.5) < 0.001 && abs(down.y - 0.25) < 0.001)
        #expect(touches.values.dropFirst().allSatisfy { $0.x == 0 && $0.y == 0 })
        #expect(touches.values.allSatisfy { $0.pointer == 0 })
    }

    @Test func aDisabledViewStartsNothingButADragStartedBeforeStillLifts() {
        let (view, window, touches) = makeView(enabled: false)
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.mouseUp(with: mouse(.leftMouseUp, 50, 150, in: window))
        #expect(touches.values.isEmpty)
        view.isEnabled = true
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.isEnabled = false
        view.mouseUp(with: mouse(.leftMouseUp, 50, 150, in: window))
        #expect(touches.values.map(\.phase) == [.down, .up])
    }

    @Test func aDownInTheLetterboxIsIgnored() {
        let (view, window, touches) = makeView()
        view.pixelSize = CGSize(width: 100, height: 100)                     // square picture: 50 pt bands above and below
        view.mouseDown(with: mouse(.leftMouseDown, 50, 190, in: window))
        view.mouseDragged(with: mouse(.leftMouseDragged, 50, 100, in: window))
        #expect(touches.values.isEmpty)
    }

    @Test func goingAwayMidDragLiftsTheTouch() {
        let (view, window, touches) = makeView()
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.liftAll()
        #expect(touches.values.map(\.phase) == [.down, .up])
        view.liftAll()
        #expect(touches.values.count == 2)
    }

    // MARK: Keyboard focus and keys (#348)

    /// A window whose key state a test sets (a borderless window never becomes key).
    final class KeyWindow: NSWindow {
        var keyState = false
        override var isKeyWindow: Bool { keyState }
        override var canBecomeKey: Bool { true }
    }

    final class Typed { var calls: [[SimulatorKeyAction]] = []; var focus: [Bool] = [] }

    private func makeKeyed(enabled: Bool = true, key: Bool = true) -> (SimulatorInputView, KeyWindow, Typed) {
        let typed = Typed()
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 200), styleMask: .titled, backing: .buffered, defer: true)
        window.keyState = key
        let view = SimulatorInputView(frame: NSRect(x: 0, y: 0, width: 100, height: 200))
        view.pixelSize = CGSize(width: 100, height: 200)
        view.isEnabled = enabled
        view.sendText = { typed.calls.append($0) }
        view.onFocusChange = { typed.focus.append($0) }
        window.contentView = view
        return (view, window, typed)
    }

    private func keyEvent(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters.lowercased(),
                         isARepeat: false, keyCode: code)!
    }

    @Test func aClickOnAnEnabledPictureTakesKeyboardFocus() {
        let (view, window, typed) = makeKeyed()
        #expect(view.acceptsFirstResponder)
        #expect(window.firstResponder !== view)                 // no auto-focus
        view.mouseDown(with: mouse(.leftMouseDown, 50, 100, in: window))
        view.mouseUp(with: mouse(.leftMouseUp, 50, 100, in: window))
        #expect(window.firstResponder === view)
        #expect(typed.focus == [true])
    }

    @Test func aDisabledViewRefusesFocusAndIgnoresKeys() {
        let (view, window, typed) = makeKeyed(enabled: false)
        #expect(!view.acceptsFirstResponder)
        view.mouseDown(with: mouse(.leftMouseDown, 50, 100, in: window))
        #expect(window.firstResponder !== view)
        view.keyDown(with: keyEvent("a", 0, in: window))
        #expect(typed.calls.isEmpty)
        #expect(typed.focus.isEmpty)
    }

    @Test func keyDownSendsTheMappedActionsInOrder() {
        let (view, window, typed) = makeKeyed()
        view.keyDown(with: keyEvent("a", 0, in: window))
        view.keyDown(with: keyEvent("\r", 36, in: window))
        view.keyDown(with: keyEvent("@", 19, .shift, in: window))
        view.keyDown(with: keyEvent("\u{F702}", 123, in: window))
        #expect(typed.calls == [[.text("a")], [.key("return")], [.text("@")], [.key("left")]])
    }

    @Test func unhandledKeysAreNotSent() {
        let (view, window, typed) = makeKeyed()
        view.keyDown(with: keyEvent("é", 14, in: window))
        view.keyDown(with: keyEvent("\u{F728}", 117, in: window))
        view.keyDown(with: keyEvent("c", 8, .command, in: window))
        view.keyDown(with: keyEvent("c", 8, .control, in: window))
        #expect(typed.calls.isEmpty)
    }

    @Test func commandKeyEquivalentsAreNotConsumed() {
        let (view, window, typed) = makeKeyed()
        #expect(!view.performKeyEquivalent(with: keyEvent("c", 8, .command, in: window)))
        #expect(!view.performKeyEquivalent(with: keyEvent("v", 9, [.command, .shift], in: window)))
        #expect(typed.calls.isEmpty)
    }

    @Test func focusFollowsTheKeyWindow() {
        let (view, window, typed) = makeKeyed(key: false)
        window.makeFirstResponder(view)
        #expect(typed.focus.isEmpty)                            // first responder, but the window is not key
        window.keyState = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        window.keyState = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        for _ in 0..<2 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        #expect(typed.focus == [true, false])
    }

    @Test func resigningFirstResponderReportsFocusLost() {
        let (view, window, typed) = makeKeyed()
        window.makeFirstResponder(view)
        window.makeFirstResponder(nil)
        #expect(typed.focus == [true, false])
    }

    @Test func becomingDisabledResignsAndReportsFocusLost() {
        let (view, window, typed) = makeKeyed()
        window.makeFirstResponder(view)
        view.isEnabled = false
        #expect(window.firstResponder !== view)
        #expect(typed.focus == [true, false])
        view.keyDown(with: keyEvent("a", 0, in: window))
        #expect(typed.calls.isEmpty)
    }

    @Test func removalFromTheWindowReportsFocusLost() {
        let (view, window, typed) = makeKeyed()
        window.makeFirstResponder(view)
        view.removeFromSuperview()
        #expect(typed.focus == [true, false])
        #expect(window.firstResponder !== view)
    }

    @Test func removalWithoutFocusReportsNothing() {
        let (view, _, typed) = makeKeyed()
        view.removeFromSuperview()
        #expect(typed.focus.isEmpty)
    }

    @Test func focusReportsInsideAnUpdatePassAreDeferredAndTheLastValueWins() async {
        let (view, window, typed) = makeKeyed()
        window.makeFirstResponder(view)
        #expect(typed.focus == [true])
        view.deferringFocusReports = true                       // what updateNSView sets around its assignments
        view.isEnabled = false                                  // resigns: focus lost
        #expect(typed.focus == [true], "not delivered re-entrantly")
        view.deferringFocusReports = false
        for _ in 0..<2 { await Task.yield() }
        #expect(typed.focus == [true, false])
    }

    @Test func aFlapInsideOnePassDeliversOnlyTheFinalState() async {
        let (view, window, typed) = makeKeyed()
        view.deferringFocusReports = true
        window.makeFirstResponder(view)                         // true
        window.makeFirstResponder(nil)                          // false
        window.makeFirstResponder(view)                         // true again
        view.deferringFocusReports = false
        for _ in 0..<2 { await Task.yield() }
        #expect(typed.focus == [true])
        window.makeFirstResponder(nil)
        #expect(typed.focus == [true, false], "outside a pass reports stay immediate")
    }

    @Test func aFlapBackToTheDeliveredStateDeliversNothing() async {
        let (view, window, typed) = makeKeyed()
        view.deferringFocusReports = true
        window.makeFirstResponder(view)
        window.makeFirstResponder(nil)
        view.deferringFocusReports = false
        for _ in 0..<2 { await Task.yield() }
        #expect(typed.focus.isEmpty)
    }

    @Test func aDismantledViewReportsItsFocusLossLater() async {
        let (view, window, typed) = makeKeyed()
        window.makeFirstResponder(view)
        SimulatorInputLayer.dismantleNSView(view, coordinator: ())
        view.removeFromSuperview()
        #expect(typed.focus == [true])
        for _ in 0..<2 { await Task.yield() }
        #expect(typed.focus == [true, false])
    }

    @Test func droppedKeysAreConsumedAndCommandAndControlPassThrough() {
        let (view, window, _) = makeKeyed()
        #expect(view.disposition(for: keyEvent("é", 14, in: window)) == .dropped)
        #expect(view.disposition(for: keyEvent("\u{F728}", 117, in: window)) == .dropped)
        #expect(view.disposition(for: keyEvent("c", 8, .command, in: window)) == .passThrough)
        #expect(view.disposition(for: keyEvent("c", 8, .control, in: window)) == .passThrough)
        #expect(view.disposition(for: keyEvent("a", 0, in: window)) == .send([.text("a")]))
        view.isEnabled = false
        #expect(view.disposition(for: keyEvent("a", 0, in: window)) == .passThrough)
    }

    @Test func optionProducedCharactersAreSentAndNonASCIIOnesDropped() {
        let (view, window, typed) = makeKeyed()
        view.keyDown(with: keyEvent("@", 19, .option, in: window))
        view.keyDown(with: keyEvent("ß", 1, .option, in: window))
        #expect(typed.calls == [[.text("@")]])
    }

    // MARK: Pose settling (#349)

    /// A trackpad scroll event at `(x, y)` (window coordinates, y up; the test windows sit at the screen origin).
    private func scrollEvent(phase: Int64, dy: Int32, at point: CGPoint = CGPoint(x: 50, y: 100)) -> NSEvent {
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: 0, wheel3: 0)!
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: point.x, y: screenHeight - point.y)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        return NSEvent(cgEvent: cg)!
    }

    @Test func pointerDownsAreDroppedWhileTheMotionSettlesAndDeliveredAfter() {
        let (view, window, touches) = makeView()
        view.isSettling = true
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.mouseDragged(with: mouse(.leftMouseDragged, 60, 150, in: window))
        view.mouseUp(with: mouse(.leftMouseUp, 60, 150, in: window))
        #expect(touches.values.isEmpty)
        view.isSettling = false
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.mouseUp(with: mouse(.leftMouseUp, 50, 150, in: window))
        #expect(touches.values.map(\.phase) == [.down, .up])
    }

    @Test func aDragStartedBeforeSettlingStillLifts() {
        let (view, window, touches) = makeView()
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.isSettling = true
        view.mouseUp(with: mouse(.leftMouseUp, 50, 150, in: window))
        #expect(touches.values.map(\.phase) == [.down, .up])
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        #expect(touches.values.count == 2, "a new down while settling is ignored")
    }

    @Test func aScrollOpenBeforeSettlingEndsCleanlyAndNewOnesAreDropped() {
        let (view, _, touches) = makeView()
        view.scrollWheel(with: scrollEvent(phase: 1, dy: 5))
        view.scrollWheel(with: scrollEvent(phase: 2, dy: 5))
        let before = touches.values.count
        #expect(before > 0 && touches.values.first?.phase == .down)
        view.isSettling = true
        #expect(touches.values.last?.phase == .up, "settling lifts the open scroll drag")
        let lifted = touches.values.count
        view.scrollWheel(with: scrollEvent(phase: 2, dy: 5))
        view.scrollWheel(with: scrollEvent(phase: 4, dy: 0))
        #expect(touches.values.count == lifted, "no stray touch after the lift")
        view.scrollWheel(with: scrollEvent(phase: 1, dy: 5))
        #expect(touches.values.count == lifted, "new scrolls while settling are dropped")
        view.isSettling = false
        view.scrollWheel(with: scrollEvent(phase: 1, dy: 5))
        view.scrollWheel(with: scrollEvent(phase: 4, dy: 0))
        #expect(touches.values.count > lifted)
        #expect(touches.values.last?.phase == .up)
    }

    @Test func keyboardFocusSurvivesSettlingAndKeysStillSend() {
        let (view, window, typed) = makeKeyed()
        window.makeFirstResponder(view)
        #expect(typed.focus == [true])
        view.isSettling = true
        #expect(window.firstResponder === view)
        #expect(view.acceptsFirstResponder)
        view.keyDown(with: keyEvent("a", 0, in: window))
        #expect(typed.calls == [[.text("a")]])
        view.isSettling = false
        #expect(window.firstResponder === view)
        #expect(typed.focus == [true], "no focus flap")
    }

    @Test func aClickWhileSettlingStillTakesFocusButSendsNoTouch() {
        let (view, window, typed) = makeKeyed()
        let touches = Touches()
        view.send = { touches.values.append($0) }
        view.isSettling = true
        view.mouseDown(with: mouse(.leftMouseDown, 50, 100, in: window))
        view.mouseUp(with: mouse(.leftMouseUp, 50, 100, in: window))
        #expect(touches.values.isEmpty)
        #expect(window.firstResponder === view)
        #expect(typed.focus == [true])
    }

    @Test func notSettlingBehavesAsBefore() {
        let (view, window, touches) = makeView()
        #expect(!view.isSettling)
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.mouseUp(with: mouse(.leftMouseUp, 50, 150, in: window))
        #expect(touches.values.map(\.phase) == [.down, .up])
    }

    // MARK: Paste

    private func board(_ string: String?) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("percolator.test.\(UUID().uuidString)"))
        board.clearContents()
        if let string { board.setString(string, forType: .string) }
        return board
    }

    @Test func commandVPastesThePasteboardTextWhenFocused() {
        let (view, window, typed) = makeKeyed()
        view.pasteboard = board("hello")
        window.makeFirstResponder(view)
        #expect(view.performKeyEquivalent(with: keyEvent("v", 9, .command, in: window)))
        #expect(typed.calls == [[.text("hello")]])
    }

    @Test func pasteDropsNonASCII() {
        let (view, window, typed) = makeKeyed()
        view.pasteboard = board("héllo 😀")
        window.makeFirstResponder(view)
        #expect(view.performKeyEquivalent(with: keyEvent("v", 9, .command, in: window)))
        #expect(typed.calls == [[.text("hllo ")]])
    }

    @Test func anEmptyOrNonStringPasteboardIsANoOp() {
        let (view, window, typed) = makeKeyed()
        window.makeFirstResponder(view)
        view.pasteboard = board(nil)
        _ = view.performKeyEquivalent(with: keyEvent("v", 9, .command, in: window))
        let image = board(nil)
        image.setData(Data([1, 2, 3]), forType: .png)
        view.pasteboard = image
        view.paste(nil)
        view.pasteboard = board("é")
        view.paste(nil)
        #expect(typed.calls.isEmpty)
    }

    @Test func aDisabledOrUnfocusedViewDoesNotPaste() {
        let (view, window, typed) = makeKeyed()
        view.pasteboard = board("x")
        #expect(!view.performKeyEquivalent(with: keyEvent("v", 9, .command, in: window)))   // not first responder
        window.makeFirstResponder(view)
        view.isEnabled = false
        #expect(!view.performKeyEquivalent(with: keyEvent("v", 9, .command, in: window)))
        view.paste(nil)
        #expect(typed.calls.isEmpty)
    }

    @Test func otherCommandCombosStayWithTheApp() {
        let (view, window, typed) = makeKeyed()
        view.pasteboard = board("x")
        window.makeFirstResponder(view)
        #expect(!view.performKeyEquivalent(with: keyEvent("c", 8, .command, in: window)))
        #expect(!view.performKeyEquivalent(with: keyEvent("v", 9, [.command, .shift], in: window)))
        #expect(!view.performKeyEquivalent(with: keyEvent("v", 9, [.command, .option], in: window)))
        #expect(typed.calls.isEmpty)
    }

    @Test func aLongPasteArrivesWholeAndInOrder() {
        let (view, window, typed) = makeKeyed()
        let long = (0..<2500).map { String(UnicodeScalar(UInt8(97 + $0 % 26))) }.joined()
        view.pasteboard = board(long)
        window.makeFirstResponder(view)
        _ = view.performKeyEquivalent(with: keyEvent("v", 9, .command, in: window))
        #expect(typed.calls == [[.text(long)]])      // the session chunks it at 1000 characters, in order
    }
}
#endif
