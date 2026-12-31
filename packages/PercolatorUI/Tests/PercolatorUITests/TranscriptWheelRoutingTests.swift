import AppKit
import Testing
@testable import PercolatorUI

/// Which wheel gestures over the transcript go to the transcript instead of a nested scroller (#550).
@Suite(.timeLimit(.minutes(1))) struct TranscriptWheelRoutingTests {
    private static let codeBlock = TranscriptWheelRouting.Hit.nestedScroller(scrollsVertically: false)
    private static let toolBody = TranscriptWheelRouting.Hit.nestedScroller(scrollsVertically: true)

    @Test func aVerticalGestureOverACodeBlockGoesToTheTranscriptMomentumIncluded() {
        var routing = TranscriptWheelRouting()
        #expect(routing.route(.began, deltaX: 1, deltaY: 6) { Self.codeBlock })
        #expect(routing.route(.continuing, deltaX: 9, deltaY: 0) { Issue.record("asked mid-gesture"); return .outside })
        #expect(routing.route(.continuing, deltaX: 0, deltaY: 30) { .outside })
    }

    @Test func aHorizontalGestureOverACodeBlockStaysWithTheCodeBlock() {
        var routing = TranscriptWheelRouting()
        #expect(!routing.route(.began, deltaX: -6, deltaY: 2) { Self.codeBlock })
        #expect(!routing.route(.continuing, deltaX: 0, deltaY: 20) { Self.codeBlock })
    }

    @Test func aDiagonalTieStaysWithTheViewUnderThePointer() {
        var routing = TranscriptWheelRouting()
        #expect(!routing.route(.began, deltaX: 4, deltaY: -4) { Self.codeBlock })
    }

    @Test func aScrollerThatScrollsVerticallyKeepsItsGesture() {
        var routing = TranscriptWheelRouting()
        #expect(!routing.route(.began, deltaX: 0, deltaY: 6) { Self.toolBody })
        #expect(!routing.route(.continuing, deltaX: 0, deltaY: 6) { Self.toolBody })
    }

    @Test func gesturesOutsideANestedScrollerAreLeftAlone() {
        var routing = TranscriptWheelRouting()
        #expect(!routing.route(.began, deltaX: 0, deltaY: 6) { .transcript })
        #expect(!routing.route(.began, deltaX: 0, deltaY: 6) { .outside })
    }

    @Test func eachGestureIsDecidedAfresh() {
        var routing = TranscriptWheelRouting()
        #expect(routing.route(.began, deltaX: 0, deltaY: 6) { Self.codeBlock })
        #expect(!routing.route(.began, deltaX: 0, deltaY: 6) { Self.toolBody })
        #expect(!routing.route(.continuing, deltaX: 0, deltaY: 6) { Self.codeBlock })
    }

    @Test func aClassicWheelIsDecidedPerTickAndLeavesNothingBehind() {
        var routing = TranscriptWheelRouting()
        #expect(routing.route(.classic, deltaX: 0, deltaY: 3) { Self.codeBlock })
        #expect(!routing.redirecting)
        #expect(!routing.route(.classic, deltaX: 0, deltaY: 3) { .transcript })
        #expect(!routing.route(.continuing, deltaX: 0, deltaY: 3) { Self.codeBlock })
    }

    @Test(arguments: [(100.0, 100.0, false), (100.5, 100.0, false), (102.0, 100.0, true), (40.0, 100.0, false)])
    func scrollsVerticallyOnlyWhenTheDocumentIsTaller(document: Double, visible: Double, expected: Bool) {
        #expect(TranscriptWheelRouting.scrollsVertically(documentHeight: document, visibleHeight: visible) == expected)
    }
}

/// The macOS router's view walk and lifetime (#550).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptWheelRouterTests {
    /// A transcript scroll view whose document holds a 300 pt wide, 40 pt tall code block scroller (wider content) and
    /// a 100 pt tall tool body scroller (taller content).
    @MainActor private struct Fixture {
        let outer = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let codeText = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 40))
        let bodyText = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 1000))

        init() {
            let code = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
            code.documentView = codeText
            let body = NSScrollView(frame: NSRect(x: 0, y: 100, width: 300, height: 100))
            body.documentView = bodyText
            let document = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 2000))
            document.addSubview(row)
            row.addSubview(code)
            row.addSubview(body)
            outer.documentView = document
        }
    }

    @Test func classifiesTheViewUnderThePointer() {
        let fixture = Fixture()
        #expect(TranscriptWheelRouter.hit(fixture.codeText, in: fixture.outer) == .nestedScroller(scrollsVertically: false))
        #expect(TranscriptWheelRouter.hit(fixture.bodyText, in: fixture.outer) == .nestedScroller(scrollsVertically: true))
        #expect(TranscriptWheelRouter.hit(fixture.row, in: fixture.outer) == .transcript)
        #expect(TranscriptWheelRouter.hit(NSView(), in: fixture.outer) == .outside)
        #expect(TranscriptWheelRouter.hit(nil, in: fixture.outer) == .outside)
        #expect(TranscriptWheelRouter.hit(fixture.outer, in: fixture.outer) == .outside)
    }

    @Test func theTableStartsTheMonitorAndDismantleRemovesIt() {
        let coordinator = TranscriptTableCoordinator()
        #expect(!coordinator.wheelRouter.isMonitoring)
        let scrollView = coordinator.makeScrollView()
        #expect(coordinator.wheelRouter.isMonitoring)
        #expect(coordinator.wheelRouter.scrollView === scrollView)
        coordinator.dismantle()
        #expect(!coordinator.wheelRouter.isMonitoring)
        coordinator.dismantle()
        #expect(!coordinator.wheelRouter.isMonitoring)
    }

    /// A scroll event with CGEvent scroll phase `phase` and momentum phase `momentum` (0 = none).
    private static func scrollEvent(phase: Int64, momentum: Int64 = 0, up: Int32 = 5) throws -> NSEvent {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: up, wheel2: 0, wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: phase == 0 && momentum == 0 ? 0 : 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return try #require(NSEvent(cgEvent: cg))
    }

    @Test func eventStagesFollowTheGesturePhases() throws {
        #expect(TranscriptWheelRouter.stage(of: try Self.scrollEvent(phase: 0)) == .classic)
        #expect(TranscriptWheelRouter.stage(of: try Self.scrollEvent(phase: 128)) == .began)
        #expect(TranscriptWheelRouter.stage(of: try Self.scrollEvent(phase: 1)) == .began)
        #expect(TranscriptWheelRouter.stage(of: try Self.scrollEvent(phase: 2)) == .continuing)
        #expect(TranscriptWheelRouter.stage(of: try Self.scrollEvent(phase: 4)) == .continuing)
        #expect(TranscriptWheelRouter.stage(of: try Self.scrollEvent(phase: 0, momentum: 2)) == .continuing)
    }

    /// #1704: a scroll up over the transcript is told when wanted, whoever takes the event; never a scroll down, nor one
    /// over a tool body that scrolls itself.
    @Test func aScrollUpOverTheTranscriptIsTold() throws {
        let router = TranscriptWheelRouter()
        var (told, wanted, asked) = (0, true, 0)
        router.onScrollUp = { told += 1 }
        router.wantsScrollUp = { wanted }
        func scroll(_ up: Int32, _ hit: TranscriptWheelRouting.Hit) throws {
            router.noteScrollUp(try Self.scrollEvent(phase: 0, up: up)) { asked += 1; return hit }
        }
        try scroll(5, .transcript)
        try scroll(5, .nestedScroller(scrollsVertically: false))
        #expect(told == 2)
        try scroll(5, .nestedScroller(scrollsVertically: true))
        try scroll(5, .outside)
        try scroll(-5, .transcript)
        #expect(told == 2)
        wanted = false
        asked = 0
        try scroll(5, .transcript)
        #expect(told == 2 && asked == 0, "no hit test for a scroll nobody waits for")
    }

    @Test func startingTwiceKeepsOneMonitor() {
        let router = TranscriptWheelRouter()
        router.start()
        router.start()
        #expect(router.isMonitoring)
        router.stop()
        #expect(!router.isMonitoring)
    }
}
