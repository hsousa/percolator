import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The footer card's list vs summary rule (#597): running jobs first, then waiting ones; up to two waiting are listed,
/// three or more fold into one summary row.
@Suite(.timeLimit(.minutes(1))) struct SlotQueueSectionsTests {
    private func job(_ id: String, _ state: SlotJobState, pool: String = "xcode", session: SessionID? = SlotPresentationTests.mine,
                     worktree: String = "/w/snt-1") -> SlotJob {
        SlotPresentationTests.job(id, state: state, worktree: worktree, session: session, pool: pool)
    }

    private func ids(_ jobs: [SlotJob]) -> [String] { jobs.map(\.id) }

    @Test func theThresholdIsTwo() {
        #expect(SlotQueueSections.listedWaitingLimit == 2)
    }

    @Test(arguments: [0, 1, 2])
    func upToTwoWaitingAreListed(count: Int) {
        let waiting = (0..<count).map { job("xcode:w\($0)", .waiting) }
        let sections = SlotQueueSections(jobs: [job("xcode:r", .running)] + waiting, summarizesWaiting: true)
        #expect(ids(sections.running) == ["xcode:r"])
        #expect(sections.waiting == .listed(waiting))
        #expect(sections.listedJobs.map(\.id) == ["xcode:r"] + waiting.map(\.id))
    }

    @Test(arguments: [3, 6])
    func threeOrMoreWaitingFoldIntoTheSummary(count: Int) {
        let waiting = (0..<count).map { job("xcode:w\($0)", .waiting) }
        let sections = SlotQueueSections(jobs: [job("xcode:r", .running)] + waiting, summarizesWaiting: true)
        #expect(sections.waiting == .summarized(waiting))
        // Only the running rows are drawn in place: the card's height no longer grows with the queue.
        #expect(ids(sections.listedJobs) == ["xcode:r"])
    }

    @Test func withoutSummarizingEveryWaitingJobIsListed() {
        // The menu bar helper keeps listing every waiting job.
        let waiting = (0..<6).map { job("xcode:w\($0)", .waiting) }
        let sections = SlotQueueSections(jobs: waiting, summarizesWaiting: false)
        #expect(sections.waiting == .listed(waiting))
        #expect(sections.running.isEmpty)
        #expect(!sections.isSummarized)
    }

    @Test func withoutSummarizingTheDaemonsOrderIsKept() {
        // The menu bar lists per pool, running before waiting, exactly as the daemon sends them.
        let jobs = [job("vm:r", .running, pool: "vm"), job("vm:w", .waiting, pool: "vm"), job("xcode:r", .running), job("xcode:w", .waiting)]
        #expect(ids(SlotQueueSections(jobs: jobs, summarizesWaiting: false).listedJobs) == ["vm:r", "vm:w", "xcode:r", "xcode:w"])
    }

    @Test func isSummarizedOnlyPastTheThreshold() {
        // The popover's presentation is dropped once this turns false (the summary row it hangs off is gone).
        let three = (0..<3).map { job("xcode:w\($0)", .waiting) }
        #expect(SlotQueueSections(jobs: three, summarizesWaiting: true).isSummarized)
        #expect(!SlotQueueSections(jobs: Array(three.prefix(2)), summarizesWaiting: true).isSummarized)
    }

    @Test func runningJobsComeFirstAcrossPoolsKeepingTheDaemonsOrder() {
        // Daemon order: per pool, running before waiting.
        let jobs = [job("vm:r", .running, pool: "vm"), job("vm:w", .waiting, pool: "vm"),
                    job("xcode:r1", .running), job("xcode:r2", .running), job("xcode:w1", .waiting), job("xcode:w2", .waiting)]
        let sections = SlotQueueSections(jobs: jobs, summarizesWaiting: true)
        #expect(ids(sections.running) == ["vm:r", "xcode:r1", "xcode:r2"])
        #expect(sections.waiting == .summarized([jobs[1], jobs[4], jobs[5]]))
    }

    @Test func anEmptyQueueListsNothing() {
        let sections = SlotQueueSections(jobs: [], summarizesWaiting: true)
        #expect(sections.running.isEmpty)
        #expect(sections.waiting == .listed([]))
        #expect(sections.listedJobs.isEmpty)
    }

    @Test func theSummaryNamesTheCountAndTheNextJobsSession() {
        let waiting = [job("xcode:w0", .waiting), job("xcode:w1", .waiting, session: nil, worktree: "/w/other"), job("xcode:w2", .waiting)]
        let summary = SlotWaitingSummary(waiting: waiting, sessionName: { _ in "feature" })
        #expect(summary.text == "3 waiting · next: feature")
        #expect(summary.accessibilityLabel == "3 waiting, next: feature")
    }

    @Test func acrossPoolsNextIsTheEarliestQueuedPoolHead() {
        // Pools admit independently: each pool's first waiting job is a candidate; the one queued first runs next
        // (not simply the first pool's head).
        func waiting(_ id: String, pool: String, ago: TimeInterval, worktree: String) -> SlotJob {
            SlotPresentationTests.job(id, state: .waiting, worktree: worktree, session: nil, enqueuedAgo: ago, pool: pool)
        }
        let jobs = [waiting("vm:w1", pool: "vm", ago: 60, worktree: "/w/vm-head"),
                    waiting("xcode:w1", pool: "xcode", ago: 300, worktree: "/w/xcode-head"),
                    waiting("xcode:w2", pool: "xcode", ago: 600, worktree: "/w/xcode-second")]
        #expect(SlotWaitingSummary(waiting: jobs, sessionName: { _ in nil }).text == "3 waiting · next: xcode-head")
    }

    @Test func theSummaryFallsBackToTheFolderWhenTheNextJobHasNoKnownSession() {
        let waiting = (0..<4).map { job("xcode:w\($0)", .waiting, session: nil, worktree: "/w/snt-\($0)") }
        let summary = SlotWaitingSummary(waiting: waiting, sessionName: { _ in "unused" })
        #expect(summary.text == "4 waiting · next: snt-0")
        let unknown = SlotWaitingSummary(waiting: [job("xcode:w0", .waiting, worktree: "/w/snt-9")], sessionName: { _ in nil })
        #expect(unknown.text == "1 waiting · next: snt-9")
    }
}
