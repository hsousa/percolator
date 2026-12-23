import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The compact queue card's face (#1378).
@Suite(.timeLimit(.minutes(1))) struct BuildQueueFaceTests {
    private static let pool = SlotPool(name: "xcode", budget: 4, used: 0)

    private static func snapshot(running: Int = 0, waiting: Int = 0, simulators: Int? = nil) -> SlotSnapshot {
        let jobs = (0..<running).map { SlotPresentationTests.job("r\($0)", state: .running, admittedAgo: 60) }
            + (0..<waiting).map { SlotPresentationTests.job("w\($0)", state: .waiting, position: $0 + 1) }
        return SlotSnapshot(
            revision: 1, pools: [pool], jobs: jobs,
            simulators: simulators.map { count in (0..<count).map { SlotSimulatorPresentationTests.sim("u\($0)", .idle) } })
    }

    private static func finished(_ id: String, exit: Int32?) -> SlotQueueEntry {
        SlotQueueEntry(job: SlotPresentationTests.job(id, state: .running), finish: .exit(exit), finishedAt: SlotPresentationTests.now)
    }

    @Test func countsUseTheStatusGlyphsInOrder() {
        let face = BuildQueueFace(snapshot: Self.snapshot(running: 2, waiting: 3, simulators: 2))
        #expect(face.counts.map(\.kind) == [.running, .waiting, .simulators])
        #expect(face.counts.map(\.value) == [2, 3, 2])
        #expect(face.counts.map(\.symbol) == ["hammer", "hourglass", "iphone"])
        #expect(face.spoken == "2 running, 3 waiting, 2 simulators")
        #expect(!face.isIdle)
    }

    @Test func zeroCountsAreHidden() {
        #expect(BuildQueueFace(snapshot: Self.snapshot(running: 1)).counts.map(\.kind) == [.running])
        #expect(BuildQueueFace(snapshot: Self.snapshot(waiting: 1)).spoken == "1 waiting")
        let phones = BuildQueueFace(snapshot: Self.snapshot(simulators: 1))
        #expect(phones.counts.map(\.kind) == [.simulators])
        #expect(phones.spoken == "1 simulator")
    }

    @Test func anEmptyQueueIsIdle() {
        for face in [BuildQueueFace(snapshot: Self.snapshot()), BuildQueueFace(snapshot: Self.snapshot(simulators: 0))] {
            #expect(face.isIdle && face.rows.isEmpty && face.moreText == nil)
            #expect(face.spoken == "Idle")
        }
    }

    /// A failure lingers on an otherwise empty queue (#746); a success, or a busy queue, doesn't show one.
    @Test func aLingeringFailureShowsOnlyWithNothingQueued() {
        let ended = [Self.finished("a", exit: 65), Self.finished("b", exit: 0), Self.finished("c", exit: nil)]
        let face = BuildQueueFace(snapshot: Self.snapshot(simulators: 1), entries: ended)
        #expect(face.counts.map(\.kind) == [.failed, .simulators])
        #expect(face.counts.first?.symbol == "xmark.circle")
        #expect(face.spoken == "1 failed, 1 simulator")
        #expect(BuildQueueFace(snapshot: Self.snapshot(running: 1), entries: ended).counts.map(\.kind) == [.running])
        #expect(BuildQueueFace(snapshot: Self.snapshot(), entries: [Self.finished("b", exit: 0)]).isIdle)
    }

    @Test func atMostTwoRunningJobsShowAndTheRestAreCounted() {
        #expect(BuildQueueFace(snapshot: Self.snapshot(running: 1, waiting: 4)).rows.map(\.id) == ["r0"])
        let two = BuildQueueFace(snapshot: Self.snapshot(running: 2))
        #expect(two.rows.map(\.id) == ["r0", "r1"])
        #expect(two.moreText == nil)
        let five = BuildQueueFace(snapshot: Self.snapshot(running: 5))
        #expect(five.rows.map(\.id) == ["r0", "r1"])
        #expect(five.moreText == "+3 running")
    }
}

/// The queue popover's list and detail (#1378).
@Suite(.timeLimit(.minutes(1))) struct BuildQueuePresentationTests {
    private static func opened(_ selection: BuildQueuePresentation.Selection? = nil) -> BuildQueuePresentation {
        var state = BuildQueuePresentation()
        state.open()
        if let selection { state.select(selection) }
        return state
    }

    @Test func aRowOpensItsDetailAnotherReplacesItAndAgainClosesIt() {
        var state = Self.opened()
        #expect(state.isOpen && state.selection == nil)
        state.select(.job("a"))
        #expect(state.selection == .job("a"))
        state.select(.simulator("u"))
        #expect(state.selection == .simulator("u"))
        state.select(.simulator("u"))
        #expect(state.isOpen && state.selection == nil)
    }

    @Test func closingForgetsTheDetailAndAClosedPopoverSelectsNothing() {
        var state = Self.opened(.job("a"))
        state.close()
        #expect(!state.isOpen && state.selection == nil)
        state.open()
        #expect(state.isOpen && state.selection == nil)
        state.close()
        state.select(.job("a"))
        #expect(state.selection == nil)
    }

    /// The popover closes on the press outside it, before the card's button acts: that click must not reopen it.
    @Test func clickingTheCardAgainClosesTheQueue() {
        let start = ContinuousClock.now
        var state = BuildQueuePresentation()
        state.toggle(at: start)
        #expect(state.isOpen)
        state.dismissed(at: start + .seconds(5))
        state.toggle(at: start + .seconds(5) + .milliseconds(120))
        #expect(!state.isOpen, "the dismissing click reopened the queue")
        state.toggle(at: start + .seconds(5) + .milliseconds(300))
        #expect(state.isOpen, "the next click was swallowed too")
        // Without a dismissal first, the click itself closes it; the popover's own report then changes nothing.
        state.toggle(at: start + .seconds(8))
        #expect(!state.isOpen)
        state.dismissed(at: start + .seconds(8))
        state.toggle(at: start + .seconds(8) + .milliseconds(100))
        #expect(state.isOpen)
        state.dismissed(at: start + .seconds(9))
        state.toggle(at: start + .seconds(10))
        #expect(state.isOpen, "a click long after a dismissal opened nothing")
    }

    @Test func theJobDetailGivesWayToASmallScreen() {
        #expect(BuildQueuePopoverMetrics.jobDetailWidth(room: .infinity) == ContentWidth.slotJobPopover)
        #expect(BuildQueuePopoverMetrics.jobDetailWidth(room: 1010) == ContentWidth.slotJobPopover)
        #expect(BuildQueuePopoverMetrics.jobDetailWidth(room: 752) == 400)
        #expect(SlotJobDetailLayout(width: 400) == .stacked)
        #expect(BuildQueuePopoverMetrics.jobDetailWidth(room: 200) == BuildQueuePopoverMetrics.minJobDetail)
    }

    @Test func theDetailGoesWithItsRowAndTheListStays() {
        var job = Self.opened(.job("a"))
        job.reconcile(isVisible: true, jobs: ["a", "b"], simulators: [])
        #expect(job.selection == .job("a"))
        job.reconcile(isVisible: true, jobs: ["b"], simulators: ["a"])
        #expect(job.isOpen && job.selection == nil)

        var simulator = Self.opened(.simulator("u"))
        simulator.reconcile(isVisible: true, jobs: [], simulators: ["u"])
        #expect(simulator.selection == .simulator("u"))
        simulator.reconcile(isVisible: true, jobs: ["u"], simulators: [])
        #expect(simulator.isOpen && simulator.selection == nil)
    }

    /// The card hides with nothing to show: its popover must not come back with it.
    @Test func aHiddenCardClosesItsPopover() {
        var state = Self.opened(.job("a"))
        state.reconcile(isVisible: false, jobs: ["a"], simulators: [])
        #expect(!state.isOpen && state.selection == nil)
    }
}
