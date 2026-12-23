#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Pointer on an iPad simulator (#1544): while on, the device's pointer is where the mouse is.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorPointerInputTests {
    final class Log {
        var events: [SimulatorPointerEvent] = []
        var touches: [SimulatorTouch] = []
    }

    private struct Fixture {
        let view: SimulatorInputView
        let window: TestWindow
        let log = Log()
        let clock = ManualClock()
    }

    /// A 100 x 200 picture filling a 100 x 200 view, or letterboxed 50 pt a side in a 200 wide one.
    private func make(on: Bool = true, width: CGFloat = 100) -> Fixture {
        let f = Fixture(view: SimulatorInputView(frame: NSRect(x: 0, y: 0, width: width, height: 200)),
                        window: TestWindow(width: width, height: 200))
        let log = f.log
        f.view.pointer = SimulatorPointerInput(clock: f.clock)
        f.view.pointer.send = { log.events.append($0) }
        f.view.send = { log.touches.append($0) }
        f.view.pixelSize = CGSize(width: 100, height: 200)
        f.window.contentView = f.view
        f.view.isEnabled = true
        f.view.usesPointer = on
        return f
    }

    /// `x`, `y` from the view's top left.
    private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ modifiers: NSEvent.ModifierFlags = [], in f: Fixture) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: f.view.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: modifiers, timestamp: 0,
                           windowNumber: f.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func thePointerFollowsTheMouseWithoutAClick() {
        let f = make()
        f.view.mouseMoved(with: mouse(.mouseMoved, 25, 50, in: f))
        f.view.mouseMoved(with: mouse(.mouseMoved, 50, 150, in: f))
        #expect(f.log.events == [.begin, .move(x: 0.25, y: 0.25), .move(x: 0.5, y: 0.75)])
        #expect(f.log.touches.isEmpty)
    }

    /// A click carries its place: the one that activates the window comes without a move.
    @Test func buttonsAndDragsGoToTheDevice() {
        let f = make()
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 100, in: f))
        f.view.mouseDragged(with: mouse(.leftMouseDragged, 75, 100, in: f))
        f.view.rightMouseDown(with: mouse(.rightMouseDown, 75, 100, in: f))
        f.view.rightMouseDragged(with: mouse(.rightMouseDragged, 25, 100, in: f))
        f.view.mouseUp(with: mouse(.leftMouseUp, 25, 100, in: f))
        f.view.rightMouseUp(with: mouse(.rightMouseUp, 25, 100, in: f))
        #expect(f.log.events == [
            .begin, .move(x: 0.5, y: 0.5), .buttons(1), .move(x: 0.75, y: 0.5), .move(x: 0.75, y: 0.5), .buttons(3),
            .move(x: 0.25, y: 0.5), .move(x: 0.25, y: 0.5), .buttons(2), .move(x: 0.25, y: 0.5), .buttons(0),
        ])
        #expect(f.log.touches.isEmpty)
        #expect(f.window.firstResponder === f.view)
    }

    /// Beside the picture nothing starts; a drag leaving it goes on along its edge and still lets go.
    @Test func besideThePictureOnlyADragGoesOn() {
        let f = make(width: 200)
        f.view.mouseMoved(with: mouse(.mouseMoved, 20, 100, in: f))
        f.view.mouseDown(with: mouse(.leftMouseDown, 20, 100, in: f))
        f.view.mouseUp(with: mouse(.leftMouseUp, 100, 100, in: f))
        #expect(f.log.events == [.begin])
        f.view.mouseDown(with: mouse(.leftMouseDown, 100, 100, in: f))
        f.view.mouseDragged(with: mouse(.leftMouseDragged, 20, 100, in: f))
        f.view.mouseUp(with: mouse(.leftMouseUp, 20, 100, in: f))
        #expect(f.log.events.dropFirst() == [
            .move(x: 0.5, y: 0.5), .buttons(1), .move(x: 0, y: 0.5), .move(x: 0, y: 0.5), .buttons(0),
        ])
    }

    /// Mid pose animation places are wrong, but a held button is always let go.
    @Test func whileSettlingOnlyAReleaseGoes() {
        let f = make()
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 100, in: f))
        f.view.isSettling = true
        f.view.mouseDragged(with: mouse(.leftMouseDragged, 75, 100, in: f))
        f.view.mouseUp(with: mouse(.leftMouseUp, 75, 100, in: f))
        f.view.mouseDown(with: mouse(.leftMouseDown, 75, 100, in: f))
        #expect(f.log.events == [.begin, .move(x: 0.5, y: 0.5), .buttons(1), .buttons(0)])
    }

    @Test func commandDragStillPans() {
        let f = make()
        var pans: [CGSize] = []
        f.view.onPan = { pans.append($0) }
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 100, .command, in: f))
        f.view.mouseDragged(with: mouse(.leftMouseDragged, 60, 110, .command, in: f))
        f.view.mouseUp(with: mouse(.leftMouseUp, 60, 110, .command, in: f))
        #expect(pans == [CGSize(width: 10, height: 10)])
        #expect(f.log.events == [.begin])
    }

    /// The Mac's cursor makes way over the picture only.
    @Test func theCursorHidesOverThePictureWhileOn() {
        let f = make(width: 200)
        #expect(f.view.pointerRect == CGRect(x: 50, y: 0, width: 100, height: 200))
        f.view.isEnabled = false
        #expect(f.view.pointerRect == nil)
        f.view.isEnabled = true
        f.view.usesPointer = false
        #expect(f.view.pointerRect == nil)
    }

    /// The controls sheet, a toast: the Mac's cursor is back and the device's pointer stays put.
    @Test func overSomethingOnThePictureTheMouseIsTheMacs() {
        let f = make()
        let pane = NSView(frame: f.view.frame), sheet = NSView(frame: NSRect(x: 0, y: 100, width: 100, height: 100))
        f.window.contentView = pane
        pane.addSubview(f.view)
        pane.addSubview(sheet)                               // the top half
        f.log.events.removeAll()
        f.view.mouseMoved(with: mouse(.mouseMoved, 50, 50, in: f))
        #expect(f.log.events.isEmpty)
        #expect(f.view.pointerRect == nil)
        f.view.mouseMoved(with: mouse(.mouseMoved, 50, 150, in: f))
        #expect(f.log.events == [.move(x: 0.5, y: 0.75)])
        #expect(f.view.pointerRect == f.view.bounds)
        // A drag under it goes on.
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: f))
        f.view.mouseDragged(with: mouse(.leftMouseDragged, 50, 50, in: f))
        #expect(f.log.events.last == .move(x: 0.5, y: 0.25))
    }

    /// Movement without a button arrives only through a tracking area. It sits on the window's content view: one on the
    /// picture's own stays behind when SwiftUI moves the picture (UI test `testPointerReachesEveryEdgeOfThePicture`).
    @Test func plainMovementIsTrackedOnceOnTheWindowsContent() {
        let f = make(on: false)
        let pane = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 300)), group = NSView(frame: pane.frame)
        f.window.contentView = pane
        pane.addSubview(group)
        let areas = { pane.trackingAreas.filter { $0.options.contains(.mouseMoved) && $0.owner === f.view } }
        group.addSubview(f.view)
        #expect(areas().count == 1)
        #expect(areas().first?.options.isSuperset(of: [.activeInKeyWindow, .inVisibleRect]) == true)
        #expect(f.view.trackingAreas.isEmpty)
        f.view.removeFromSuperview()
        #expect(areas().isEmpty)
        group.addSubview(f.view)
        #expect(areas().count == 1)
    }

    /// The window's movement beside the picture is nothing to it: the Mac's cursor isn't touched either.
    @Test func movementBesideThePictureIsIgnored() {
        let f = make(width: 200)
        f.log.events.removeAll()
        f.view.mouseMoved(with: mouse(.mouseMoved, 20, 100, in: f))
        #expect(f.log.events.isEmpty)
        #expect(f.view.pointerRect != nil)
    }

    enum Way: CaseIterable { case disabled, turnedOff, dismantled, leftWindow }

    @Test(arguments: Way.allCases) func everyWayOutEndsThePointerOnce(_ way: Way) {
        let f = make()
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 100, in: f))
        switch way {
        case .disabled: f.view.isEnabled = false
        case .turnedOff: f.view.usesPointer = false
        case .dismantled: f.view.liftAll()
        case .leftWindow: f.window.contentView = nil
        }
        #expect(f.log.events == [.begin, .move(x: 0.5, y: 0.5), .buttons(1), .end])
        // The release that follows was the ended pointer's.
        f.view.pointer.button(1, down: false, at: CGPoint(x: 0.5, y: 0.5))
        #expect(f.log.events.last == .end)
    }

    @Test func inputComingBackBringsThePointerBack() {
        let f = make()
        f.view.isEnabled = false
        f.view.isEnabled = true
        #expect(f.log.events == [.begin, .end, .begin])
    }

    @Test func turnedOnMidDragLiftsTheFinger() {
        let f = make(on: false)
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 100, in: f))
        f.view.usesPointer = true
        #expect(f.log.touches.map(\.phase) == [.down, .up])
        #expect(f.log.events == [.begin])
    }

    // MARK: Scroll

    private let middle = CGPoint(x: 0.5, y: 0.5)
    private func scrolls(_ f: Fixture) -> [SimulatorPointerEvent] { f.log.events.filter { $0.kind != .begin && $0.kind != .move } }

    /// Where it starts goes first (a reconnected device has lost the place); beside the picture none starts.
    @Test func aScrollStartsOverThePictureOnly() {
        let f = make(), pointer = f.view.pointer
        pointer.scroll(dx: 0, dy: 2, phase: .began, momentum: [], at: nil)
        pointer.scroll(dx: 0, dy: 10, phase: [], momentum: [], at: nil)
        #expect(f.log.events == [.begin])
        pointer.scroll(dx: 0, dy: 10, phase: [], momentum: [], at: middle)
        pointer.scroll(dx: 0, dy: 2, phase: .began, momentum: [], at: middle)
        pointer.scroll(dx: 0, dy: 3, phase: .changed, momentum: [], at: nil)
        #expect(f.log.events.dropFirst() == [
            .move(x: 0.5, y: 0.5), .scroll(dx: 0, dy: 10), .move(x: 0.5, y: 0.5), .scroll(dx: 0, dy: 2, phase: .began),
            .scroll(dx: 0, dy: 3, phase: .changed),
        ])
    }

    @Test func theViewScalesWheelLines() throws {
        let f = make()
        for units in [CGScrollEventUnit.pixel, .line] {
            let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
            // Without a window the event's place is on screen, from the primary display's top; the view's middle is (50, 100).
            cg.location = CGPoint(x: 50, y: (NSScreen.screens.first?.frame.height ?? 0) - 100)
            let event = try #require(NSEvent(cgEvent: cg))
            let step = event.hasPreciseScrollingDeltas ? 1.0 : 10
            f.log.events.removeAll()
            f.view.scrollWheel(with: event)
            #expect(scrolls(f) == [.scroll(dx: 0, dy: Double(event.scrollingDeltaY) * step)])
        }
    }

    @Test func momentumGoesOnAsTheSameScroll() {
        let f = make(), pointer = f.view.pointer
        pointer.scroll(dx: 0, dy: 0, phase: .mayBegin, momentum: [], at: middle)
        pointer.scroll(dx: 0, dy: 2, phase: .began, momentum: [], at: middle)
        pointer.scroll(dx: 1, dy: 9, phase: .changed, momentum: [], at: middle)
        pointer.scroll(dx: 0, dy: 0, phase: .ended, momentum: [], at: middle)
        pointer.scroll(dx: 0, dy: 8, phase: [], momentum: .began, at: middle)
        pointer.scroll(dx: 0, dy: 4, phase: [], momentum: .changed, at: middle)
        pointer.scroll(dx: 0, dy: 0, phase: [], momentum: .ended, at: middle)
        #expect(scrolls(f) == [
            .scroll(dx: 0, dy: 2, phase: .began), .scroll(dx: 1, dy: 9, phase: .changed), .scroll(dx: 0, dy: 8, phase: .changed),
            .scroll(dx: 0, dy: 4, phase: .changed), .scroll(dx: 0, dy: 0, phase: .ended),
        ])
    }

    @Test func aScrollWithoutMomentumEndsShortlyAfterTheLift() async {
        let f = make()
        f.view.pointer.scroll(dx: 0, dy: 2, phase: .began, momentum: [], at: middle)
        f.view.pointer.scroll(dx: 0, dy: 0, phase: .ended, momentum: [], at: middle)
        await f.clock.waitForSleepers()
        #expect(scrolls(f).count == 1)
        f.clock.advance(by: SimulatorPointerInput.coast)
        #expect(await waitFor { @MainActor in scrolls(f).last == .scroll(dx: 0, dy: 0, phase: .ended) })
        // Its late momentum is nobody's.
        f.view.pointer.scroll(dx: 0, dy: 5, phase: [], momentum: .changed, at: middle)
        #expect(scrolls(f).count == 2)
    }

    @Test func fingersBackOnStopTheMomentum() {
        let f = make(), pointer = f.view.pointer
        pointer.scroll(dx: 0, dy: 2, phase: .began, momentum: [], at: middle)
        pointer.scroll(dx: 0, dy: 8, phase: [], momentum: .changed, at: middle)
        pointer.scroll(dx: 0, dy: 3, phase: .began, momentum: [], at: middle)
        #expect(scrolls(f).map(\.phase) == [.began, .changed, .ended, .began])
        f.view.usesPointer = false
        #expect(scrolls(f).suffix(2) == [.scroll(dx: 0, dy: 0, phase: .ended), .end])
    }
}
#endif
