import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SlotRecentRunPresentationTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func run(
        label: String = "test", command: String = "xcodebuild test", ended: Bool = true, exit: Int32? = 0, started: TimeInterval? = 600,
        endedAgo: TimeInterval? = 300
    ) -> SlotTimelineSummary {
        SlotTimelineSummary(
            jobID: "xcode:7", pool: "xcode", label: label, command: command, project: "snout", worktree: "/w/snout/snt-1",
            enqueuedAt: now.addingTimeInterval(-900), startedAt: started.map { now.addingTimeInterval(-$0) },
            endedAt: endedAgo.map { now.addingTimeInterval(-$0) }, ended: ended, exit: exit)
    }

    @Test func aSucceededRun() {
        let row = SlotRecentRunPresentation(run: Self.run(), sessionName: { _ in nil }, now: Self.now)
        #expect(row.title == "test")
        #expect(row.detail == "snout · snt-1 · Xcode")
        #expect(row.state == "Succeeded")
        #expect(row.when == "5m ago")
        #expect(!row.isFailure)
        #expect(row.symbol == "checkmark.circle")
        #expect(row.accessibilityID == "build-queue-run-xcode:7")
        #expect(row.accessibilityLabel == "test, snout · snt-1 · Xcode, Succeeded, 5m ago")
    }

    @Test func aFailedRunSaysItsExit() {
        let row = SlotRecentRunPresentation(run: Self.run(exit: 65), sessionName: { _ in nil }, now: Self.now)
        #expect(row.state == "Failed · exit 65")
        #expect(row.isFailure)
        #expect(row.symbol == "xmark.circle")
    }

    /// #1615
    @Test(arguments: [
        (SlotRerun.running, "Failed · exit 65 · running again"), (.passed, "Failed · exit 65 · passed on second run"),
    ]) func aFailedRunSaysWhatItsSecondRunDid(_ rerun: SlotRerun, _ state: String) {
        var run = Self.run(exit: 65)
        run.rerun = rerun
        let row = SlotRecentRunPresentation(run: run, sessionName: { _ in nil }, now: Self.now)
        #expect(row.state == state && row.accessibilityLabel.contains(state) && !row.isFailure)
        #expect(!["xmark.circle", "checkmark.circle", "hourglass", "hammer", "questionmark.circle"].contains(row.symbol))
    }

    @Test func aRunEndedWithoutAnExit() {
        let row = SlotRecentRunPresentation(run: Self.run(exit: nil), sessionName: { _ in nil }, now: Self.now)
        #expect(row.state == "Ended · no exit recorded")
        #expect(row.isFailure)
    }

    @Test func liveRunsAreRunningOrWaiting() {
        let running = SlotRecentRunPresentation(run: Self.run(ended: false, exit: nil, endedAgo: nil), sessionName: { _ in nil }, now: Self.now)
        #expect(running.state == "Running")
        #expect(running.when == "10m ago")
        #expect(running.symbol == "hammer")
        let waiting = SlotRecentRunPresentation(run: Self.run(ended: false, exit: nil, started: nil, endedAgo: nil), sessionName: { _ in nil }, now: Self.now)
        #expect(waiting.state == "Waiting")
        #expect(waiting.when == "15m ago")
        #expect(waiting.symbol == "hourglass")
    }

    @Test func titlesFallBack() {
        #expect(SlotRecentRunPresentation(run: Self.run(label: ""), sessionName: { _ in nil }, now: Self.now).title == "xcodebuild test")
        #expect(SlotRecentRunPresentation(run: Self.run(label: "", command: ""), sessionName: { _ in nil }, now: Self.now).title == "xcode:7")
    }

    @Test func aRunWithoutDatesHasNoAge() {
        let bare = SlotTimelineSummary(jobID: "vm:1", pool: "vm", ended: true)
        let row = SlotRecentRunPresentation(run: bare, sessionName: { _ in nil }, now: Self.now)
        #expect(row.when == nil)
        #expect(row.detail == "VMs")
        #expect(row.accessibilityLabel == "vm:1, VMs, Ended · no exit recorded")
    }
}

@Suite(.timeLimit(.minutes(1))) struct SlotOutputFollowTests {
    @Test func atTheBottomWithinTheTolerance() {
        #expect(SlotOutputFollow.isAtBottom(offsetY: 600, visibleHeight: 400, contentHeight: 1_000))
        #expect(SlotOutputFollow.isAtBottom(offsetY: 590, visibleHeight: 400, contentHeight: 1_000))
        #expect(!SlotOutputFollow.isAtBottom(offsetY: 500, visibleHeight: 400, contentHeight: 1_000))
    }

    @Test func contentShorterThanTheViewIsAtTheBottom() {
        #expect(SlotOutputFollow.isAtBottom(offsetY: 0, visibleHeight: 400, contentHeight: 100))
    }

    @Test func overscrollIsAtTheBottom() {
        #expect(SlotOutputFollow.isAtBottom(offsetY: 650, visibleHeight: 400, contentHeight: 1_000))
    }
}
