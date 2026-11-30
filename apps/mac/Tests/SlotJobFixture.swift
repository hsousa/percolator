import Foundation
import PercolatorProtocol

/// A queue job for the footer's tests (its actions' tests live in PercolatorUI `SlotQueueActionsTests`, #708).
enum SlotJobFixture {
    static func job(_ seq: Int, _ state: SlotJobState, session: SessionID? = nil) -> SlotJob {
        SlotJob(
            id: "xcode:\(seq)", pool: "xcode", weight: 1, state: state, project: "p", worktree: "/w", sessionID: session,
            label: "build", command: "xcodebuild", enqueuedAt: Date(timeIntervalSince1970: 0)
        )
    }
}
