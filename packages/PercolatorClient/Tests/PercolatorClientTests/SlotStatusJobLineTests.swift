import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The running call's job line and tinted status (#1100): what the job does while it runs, the whole reason while it waits.
@Suite(.timeLimit(.minutes(1))) struct SlotStatusJobLineTests {
    typealias T = SlotStatusTests

    static func status(_ jobs: [SlotJob]) throws -> SlotStatus {
        try #require(SlotStatus.of(T.mine, in: T.snapshot(jobs)))
    }

    static let other = SessionID(host: T.host, local: "other")

    @Test func aRunningJobKeepsTheCallsStatusAndSaysWhatItRunsWithItsAge() throws {
        let status = try Self.status([T.job("xcode:1", state: .running, label: "swift test PercolatorUI", admittedAgo: 240)])
        #expect(status.callStatusText == nil)
        #expect(status.jobLineText(now: T.now) == "swift test PercolatorUI · 4m")
        #expect(status.isWaiting == false)
    }

    @Test func theLineNeverShortensTheLane() throws {
        let long = String(repeating: "x", count: 80)
        let status = try Self.status([T.job("xcode:1", state: .running, label: "", command: long, admittedAgo: 30)])
        #expect(status.jobLineText(now: T.now) == "\(long) · <1m")
    }

    @Test func aQueuedJobNamesItsPlaceTheHolderAndThePool() throws {
        let jobs = [
            T.job("integrate:1", state: .running, worktree: "/w/wt-01", project: "percolator", session: Self.other,
                  label: "test --ui", admittedAgo: 120, pool: "integrate"),
            T.job("integrate:2", state: .waiting, position: 1, label: "xcodebuild build PercolatorUI iphoneos", enqueuedAgo: 60,
                  pool: "integrate"),
        ]
        let status = try Self.status(jobs)
        #expect(status.callStatusText == "Queued · 1st")
        #expect(status.isWaiting)
        #expect(status.jobLineText(now: T.now)
            == "xcodebuild build PercolatorUI iphoneos, behind percolator/wt-01 (test --ui, running 2m) in integrate · 1m")
    }

    @Test func aQueuedJobWithNothingRunningSaysItsPlaceInThePool() throws {
        let status = try Self.status([T.job("xcode:1", state: .waiting, position: 2, enqueuedAgo: 0)])
        #expect(status.callStatusText == "Queued · 2nd")
        #expect(status.jobLineText(now: T.now) == "build, 2nd in xcode · <1m")
    }

    @Test func aMemoryHeldJobSaysThePressureAndWhatRuns() throws {
        let holder = T.job("xcode:1", state: .running, worktree: "/w/snt-2", session: Self.other, label: "test --ui", admittedAgo: 360)
        var held = T.job("xcode:2", state: .waiting, position: 1, enqueuedAgo: 120)
        held.memoryWait = .warn
        let status = try Self.status([holder, held])
        #expect(status.callStatusText == "Waiting for memory")
        #expect(status.jobLineText(now: T.now) == "build, held at memory pressure warn while snout/snt-2 runs (test --ui, 6m) · 2m")
        let alone = try Self.status([held])
        #expect(alone.jobLineText(now: T.now) == "build, held at memory pressure warn · 2m")
    }

    @Test func aFolderHeldJobNamesTheHolderRunningOrAhead() throws {
        let holder = T.job("xcode:2", state: .running, worktree: "/w/snt-2", session: nil, label: "build", admittedAgo: 360)
        var held = T.job("xcode:3", state: .waiting, position: 1, label: "test Core", enqueuedAgo: 60)
        held.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "xcode:2")
        let running = try Self.status([holder, held])
        #expect(running.callStatusText == "Waiting for folder")
        #expect(running.jobLineText(now: T.now) == "test Core, its build folder is held by snout/snt-2 (build, running 6m) · 1m")

        let ahead = T.job("xcode:4", state: .waiting, position: 1, worktree: "/w/snt-2", session: nil, label: "build")
        held.position = 2
        held.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "xcode:4")
        let next = try Self.status([ahead, held])
        #expect(next.callStatusText == "Waiting for folder")
        #expect(next.jobLineText(now: T.now) == "test Core, its build folder goes to snout/snt-2 (build) first · 1m")
    }

    @Test func aFolderHeldByAnUnlistedHolderSaysSo() throws {
        var held = T.job("xcode:3", state: .waiting, position: 1, label: "test Core", enqueuedAgo: 60)
        held.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "outside:412")
        #expect(try Self.status([held]).jobLineText(now: T.now)
            == "test Core, its build folder is held by a build outside the queue · 1m")
        held.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "xcode:9")
        #expect(try Self.status([held]).jobLineText(now: T.now) == "test Core, its build folder is held · 1m")
    }
}
