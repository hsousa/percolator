#if os(macOS)
import AppKit
import Observation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A device showing one button in its upper half; it records what was noted.
@MainActor @Observable private final class OneButtonSource: SimulatorNotesSource {
    var linkGeneration = 0
    @ObservationIgnored var added: [SimulatorNoteAddParams] = []
    @ObservationIgnored var follows = 0
    @ObservationIgnored let shown: Session
    static let buy = SimulatorUIElement(role: "Button", label: "Buy", x: 0.1, y: 0.1, w: 0.8, h: 0.3, enabled: true)

    init(_ shown: Session) { self.shown = shown }

    func session(_ id: SessionID) -> Session? { shown }
    func simulatorUITree(_ device: SimulatorDeviceParams) async throws -> SimulatorUITree {
        SimulatorUITree(width: 100, height: 200, elements: [Self.buy], app: "Shop")
    }
    func simulatorNotesEvents(for tab: SimulatorTabID) -> AsyncStream<SimulatorNotes> {
        follows += 1
        return AsyncStream { _ in }
    }
    func simulatorNotes(of target: SimulatorNotesTarget) async throws -> SimulatorNotes {
        SimulatorNotes(sessionID: target.sessionID, tabID: target.tabID, notes: [])
    }
    func addSimulatorNote(_ params: SimulatorNoteAddParams) async throws -> PromptNote {
        added.append(params)
        throw ProtocolError(code: .invalidRequest, message: "Only recorded")
    }
    func editSimulatorNote(_ params: SimulatorNoteEditParams) async throws {}
    func removeSimulatorNote(_ target: SimulatorNoteTarget) async throws {}
    func setSimulatorNotesAgent(_ params: SimulatorNoteAgentParams) async throws {}
    func sendSimulatorNotes(_ params: SimulatorNoteSendParams) async throws {}
}

/// The Mac's touch layer in notes mode (#1648): it picks controls and the app gets nothing but scrolling.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorNotesInputTests {
    private final class Log {
        var touches: [SimulatorTouch] = []
        var pointer: [SimulatorPointerEvent] = []
        var typed: [[SimulatorKeyAction]] = []
        var pans: [CGSize] = []
        var messageFocuses = 0
    }

    @MainActor private struct Fixture {
        let view = SimulatorInputView(frame: NSRect(x: 0, y: 0, width: 100, height: 200))
        let window = TestWindow(width: 100, height: 200)
        let log = Log()
        let source: OneButtonSource
        let model: TabNotesModel

        var notes: PageNotesInput {
            let log = log
            return PageNotesInput(model: model) { log.messageFocuses += 1 }
        }
        var highlighted: String? { if case .control(let control) = model.candidate { control.label } else { nil } }
    }

    private func make() -> Fixture {
        let host = PageNotesModelsTests.host, tab = SimulatorTabID(host: host, local: "m")
        var session = PageNotesModelsTests.session()
        session.simulatorTabs = [SimulatorTab(id: tab, udid: "U")]
        let source = OneButtonSource(session)
        let model = TabNotesModel(key: SimulatorTabKey(session: session.id, tab: tab), source: source, clock: ManualClock())
        model.setShown(true)
        model.activate()
        let f = Fixture(source: source, model: model), log = f.log
        f.view.pixelSize = CGSize(width: 100, height: 200)
        f.view.send = { log.touches.append($0) }
        f.view.sendText = { log.typed.append($0) }
        f.view.onPan = { log.pans.append($0) }
        f.view.pointer = SimulatorPointerInput(clock: ManualClock())
        f.view.pointer.send = { log.pointer.append($0) }
        f.window.contentView = f.view
        f.view.isEnabled = true
        return f
    }

    /// `x`, `y` from the view's top left.
    private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ modifiers: NSEvent.ModifierFlags = [], in f: Fixture) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: f.view.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: modifiers, timestamp: 0,
                           windowNumber: f.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in f: Fixture) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: f.window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    @Test func movingHighlightsAndAClickPicksWithoutTouchingTheApp() async {
        let f = make()
        f.view.notes = f.notes
        f.view.mouseMoved(with: mouse(.mouseMoved, 50, 40, in: f))
        #expect(await waitUntil { f.highlighted == "Buy" })
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 40, in: f))
        f.view.mouseUp(with: mouse(.leftMouseUp, 50, 40, in: f))
        #expect(await waitUntil { f.source.added.count == 1 })
        #expect(f.source.added.first.map { CGPoint(x: $0.x, y: $0.y) } == CGPoint(x: 0.5, y: 0.2))
        #expect(f.log.touches.isEmpty)
        f.view.mouseExited(with: mouse(.mouseMoved, 50, 40, in: f))
        #expect(await waitUntil { f.model.candidate == nil })
    }

    /// The press before the mode began is not its click.
    @Test func beginningTheModeLiftsAnOpenTouch() {
        let f = make()
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 40, in: f))
        f.view.notes = f.notes
        #expect(f.log.touches.map(\.phase) == [.down, .up])
        f.view.mouseUp(with: mouse(.leftMouseUp, 50, 40, in: f))
        #expect(f.log.touches.count == 2 && f.source.added.isEmpty)
        f.view.notes = nil
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 40, in: f))
        #expect(f.log.touches.last?.phase == .down, "off, a click is a finger again")
    }

    @Test func typingAndPastingStayOutOfTheApp() {
        let f = make()
        f.view.notes = f.notes
        f.window.makeFirstResponder(f.view)
        f.view.keyDown(with: key("a", 0, in: f))
        #expect(!f.view.performKeyEquivalent(with: key("v", 9, .command, in: f)))
        f.view.paste(nil)
        #expect(f.log.typed.isEmpty)
        f.view.keyDown(with: key("\t", 48, in: f))
        #expect(f.log.messageFocuses == 1)
        f.view.keyDown(with: key("\u{1b}", 53, in: f))
        #expect(!f.model.isActive)
    }

    @Test func theDevicesPointerPauses() {
        let f = make()
        f.view.usesPointer = true
        f.view.mouseMoved(with: mouse(.mouseMoved, 50, 40, in: f))
        f.view.notes = f.notes
        let paused = f.log.pointer
        #expect(paused.last == .end)
        f.view.mouseMoved(with: mouse(.mouseMoved, 60, 40, in: f))
        #expect(f.log.pointer == paused)
        f.view.notes = nil
        f.view.mouseMoved(with: mouse(.mouseMoved, 60, 40, in: f))
        #expect(f.log.pointer.count > paused.count)
    }

    @Test func scrollingStillMovesTheAppAndACommandDragPans() throws {
        let f = make()
        f.view.notes = f.notes
        f.view.mouseDown(with: mouse(.leftMouseDown, 50, 40, .command, in: f))
        f.view.mouseDragged(with: mouse(.leftMouseDragged, 60, 45, .command, in: f))
        f.view.mouseUp(with: mouse(.leftMouseUp, 60, 45, .command, in: f))
        #expect(f.log.pans == [CGSize(width: 10, height: 5)] && f.source.added.isEmpty && f.log.touches.isEmpty)

        for phase in [CGScrollPhase.began, .changed, .ended] {
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: phase == .ended ? 0 : 5, wheel2: 0, wheel3: 0))
            // An event of no window carries screen coordinates: they are read as the window's.
            wheel.location = CGPoint(x: 50, y: (NSScreen.screens.first?.frame.height ?? 0) - 100)
            wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            f.view.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        }
        #expect(f.log.touches.first?.phase == .down && f.log.touches.last?.phase == .up)
    }

    /// A view says so once, and takes it back for the model it told: a window's other model may have replaced it.
    @Test func onlyAShownTabFollowsItsDevice() async {
        let f = make(), shown = PageNotesShown()
        f.model.setShown(false)
        #expect(await waitUntil { f.source.follows == 1 })
        shown.tell(f.model, shown: true)
        shown.tell(f.model, shown: true)
        #expect(await waitUntil { f.source.follows == 2 })
        let other = make()
        shown.tell(other.model, shown: true)
        shown.tell(other.model, shown: false)
        shown.tell(f.model, shown: true)
        #expect(await waitUntil { f.source.follows == 3 })
    }

    /// Mid-rotation the mapping is wrong; a device that takes no input has no controls to pick.
    @Test func nothingIsPickedMidAnimationOrOnADisabledPicture() async {
        let f = make()
        f.view.notes = f.notes
        for off in [true, false] {
            f.view.isSettling = off
            f.view.isEnabled = off
            f.view.mouseDown(with: mouse(.leftMouseDown, 50, 40, in: f))
            f.view.mouseUp(with: mouse(.leftMouseUp, 50, 40, in: f))
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(f.source.added.isEmpty)
    }
}
#endif
