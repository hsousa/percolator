import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct SlotNotificationPolicyTests {
    typealias T = SlotStatusTests
    static let running = T.job("xcode:1", state: .running, enqueuedAgo: 900, admittedAgo: 700)

    @Test func nilPreviousIsBaseline() {
        #expect(SlotNotificationPolicy.finished(previous: nil, current: .empty, viewing: [], now: T.now).isEmpty)
    }

    @Test func finishedLongJobNotifies() {
        let notices = SlotNotificationPolicy.finished(previous: T.snapshot([Self.running]), current: .empty, viewing: [], now: T.now)
        #expect(notices == [SlotFinishedNotice(sessionID: T.mine, label: "build", waited: 200, ran: 700)])
    }

    @Test func thresholdBoundaryIsInclusive() {
        let at = T.job("xcode:1", state: .running, enqueuedAgo: 600, admittedAgo: 10)
        let under = T.job("xcode:2", state: .running, enqueuedAgo: 599, admittedAgo: 10)
        #expect(SlotNotificationPolicy.finished(previous: T.snapshot([at]), current: .empty, viewing: [], now: T.now).count == 1)
        #expect(SlotNotificationPolicy.finished(previous: T.snapshot([under]), current: .empty, viewing: [], now: T.now).isEmpty)
    }

    @Test func viewedSessionIsSuppressed() {
        #expect(SlotNotificationPolicy.finished(previous: T.snapshot([Self.running]), current: .empty, viewing: [T.mine], now: T.now).isEmpty)
    }

    @Test func unmatchedJobIsIgnored() {
        let job = T.job("xcode:1", state: .running, session: nil, enqueuedAgo: 900, admittedAgo: 700)
        #expect(SlotNotificationPolicy.finished(previous: T.snapshot([job]), current: .empty, viewing: [], now: T.now).isEmpty)
    }

    @Test func vanishedWaitingJobIsACancelNotAFinish() {
        let waiting = T.job("xcode:1", state: .waiting, position: 1, enqueuedAgo: 900)
        #expect(SlotNotificationPolicy.finished(previous: T.snapshot([waiting]), current: .empty, viewing: [], now: T.now).isEmpty)
    }

    @Test func stillRunningIsNotFinished() {
        let current = T.snapshot([Self.running])
        #expect(SlotNotificationPolicy.finished(previous: T.snapshot([Self.running]), current: current, viewing: [], now: T.now).isEmpty)
    }

    @Test func commandStandsInForAnEmptyLabel() {
        let job = T.job("xcode:1", state: .running, label: "", command: "make", enqueuedAgo: 900, admittedAgo: 700)
        let notices = SlotNotificationPolicy.finished(previous: T.snapshot([job]), current: .empty, viewing: [], now: T.now)
        #expect(notices.first?.label == "make")
    }
}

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
