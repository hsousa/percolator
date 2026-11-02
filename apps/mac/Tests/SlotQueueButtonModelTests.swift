import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite struct SlotQueueButtonModelTests {
    static func job(_ seq: Int, _ state: SlotJobState) -> SlotJob {
        SlotJob(
            id: "xcode:\(seq)", pool: "xcode", weight: 1, state: state, project: "p", worktree: "/w", label: "build",
            command: "xcodebuild", enqueuedAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func anEmptyQueueHidesTheButton() {
        let model = SlotQueueButtonModel(snapshot: .empty)
        #expect(!model.isVisible)
        #expect(model.title == "")
    }

    @Test func theTitleCountsRunningAndWaitingJobs() {
        let model = SlotQueueButtonModel(snapshot: SlotSnapshot(
            revision: 1, pools: [], jobs: [Self.job(1, .running), Self.job(2, .waiting), Self.job(3, .waiting)]
        ))
        #expect(model.isVisible)
        #expect(model.running == 1)
        #expect(model.waiting == 2)
        #expect(model.title == "1 running · 2 waiting")
    }

    @Test func aQueueWithOnlyWaitingJobsStillShowsTheButton() {
        let model = SlotQueueButtonModel(snapshot: SlotSnapshot(revision: 1, pools: [], jobs: [Self.job(1, .waiting)]))
        #expect(model.isVisible)
        #expect(model.title == "0 running · 1 waiting")
    }

    @Test func onlyARunningJobAsksBeforeItIsCancelled() {
        #expect(SlotQueueButtonModel.asksBeforeCancelling(Self.job(1, .running)))
        #expect(!SlotQueueButtonModel.asksBeforeCancelling(Self.job(2, .waiting)))
    }
}
