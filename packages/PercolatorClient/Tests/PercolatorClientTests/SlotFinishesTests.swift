import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The one "which jobs left" rule (#746): running ones ran, waiting ones left; order kept, remaining ones never listed.
@Suite(.timeLimit(.minutes(1))) struct SlotFinishesTests {
    typealias T = SlotStatusTests

    @Test func runningJobsThatLeftRanWaitingOnesLeft() {
        let previous = [
            T.job("xcode:1", state: .running, enqueuedAgo: 9, admittedAgo: 5), T.job("xcode:2", state: .waiting, enqueuedAgo: 8),
            T.job("vm:1", state: .running, enqueuedAgo: 7, admittedAgo: 1), T.job("xcode:3", state: .waiting, enqueuedAgo: 6),
        ]
        let (ran, left) = SlotFinishes.vanished(previous: previous, current: [previous[3]])
        #expect(ran.map(\.id) == ["xcode:1", "vm:1"])
        #expect(left.map(\.id) == ["xcode:2"])
        #expect(SlotFinishes.vanished(previous: previous, current: previous) == ([], []))
        #expect(SlotFinishes.vanished(previous: [], current: previous) == ([], []))
    }

    @Test func aJobsLaneIsItsLabelElseItsCommand() {
        var job = T.job("xcode:1", state: .running, enqueuedAgo: 1, admittedAgo: 1)
        job.label = "test --ui"
        #expect(job.lane == "test --ui")
        job.label = ""
        #expect(job.lane == job.command)
    }
}
