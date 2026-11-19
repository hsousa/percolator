import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct SlotStatusTests {
    static let host = HostID(rawValue: "h")
    static let mine = SessionID(host: host, local: "mine")
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func job(
        _ id: String, state: SlotJobState, position: Int? = nil, worktree: String = "/w/snt-1", project: String = "snout",
        session: SessionID? = mine, label: String = "build", command: String = "xcodebuild -scheme X",
        enqueuedAgo: TimeInterval = 0, admittedAgo: TimeInterval? = nil, pool: String = "xcode"
    ) -> SlotJob {
        SlotJob(
            id: id, pool: pool, weight: 1, state: state, position: position, project: project, worktree: worktree,
            sessionID: session, label: label, command: command, enqueuedAt: now.addingTimeInterval(-enqueuedAgo),
            admittedAt: admittedAgo.map { now.addingTimeInterval(-$0) }
        )
    }

    static func snapshot(_ jobs: [SlotJob]) -> SlotSnapshot { SlotSnapshot(revision: 1, pools: [], jobs: jobs) }

    @Test func runningChip() throws {
        let status = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([Self.job("xcode:1", state: .running, admittedAgo: 180)])))
        #expect(status.chipText(now: Self.now) == "Running build · 3m")
    }

    @Test func runningFallsBackToTheCommandAndTruncates() throws {
        let long = String(repeating: "x", count: 80)
        let status = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([
            Self.job("xcode:1", state: .running, label: "", command: long, admittedAgo: 30)
        ])))
        #expect(status.chipText(now: Self.now) == "Running \(String(repeating: "x", count: 39))… · <1m")
    }

    @Test func waitingSecondBehindTheHeadHolder() throws {
        let other = SessionID(host: Self.host, local: "other")
        let jobs = [
            Self.job("xcode:1", state: .running, worktree: "/w/snt-2", session: other, label: "test --ui", admittedAgo: 360),
            Self.job("xcode:2", state: .running, worktree: "/w/snt-3", session: nil, label: "later", admittedAgo: 60),
            Self.job("xcode:3", state: .waiting, position: 2, worktree: "/w/snt-1")
        ]
        let status = try #require(SlotStatus.of(Self.mine, in: Self.snapshot(jobs)))
        #expect(status.chipText(now: Self.now) == "Queued · 2nd, behind snout/snt-2 (test --ui, 6m)")
    }

    @Test func waitingWithNothingRunningIsFirst() throws {
        let status = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([Self.job("xcode:1", state: .waiting, position: 1)])))
        #expect(status.chipText(now: Self.now) == "Queued · 1st")
    }

    @Test func holderIsFromTheSamePool() throws {
        let jobs = [
            Self.job("sim:1", state: .running, worktree: "/w/snt-9", session: nil, admittedAgo: 600, pool: "sim"),
            Self.job("xcode:3", state: .waiting, position: 1)
        ]
        let status = try #require(SlotStatus.of(Self.mine, in: Self.snapshot(jobs)))
        #expect(status.phase == .waiting(position: 1, behind: nil))
    }

    @Test func runningBeatsWaitingThenLowestPosition() throws {
        let waiting = [Self.job("xcode:5", state: .waiting, position: 4), Self.job("xcode:6", state: .waiting, position: 2)]
        #expect(SlotStatus.of(Self.mine, in: Self.snapshot(waiting))?.job.id == "xcode:6")
        let both = waiting + [Self.job("xcode:7", state: .running, admittedAgo: 10)]
        #expect(SlotStatus.of(Self.mine, in: Self.snapshot(both))?.job.id == "xcode:7")
    }

    @Test func noJobsForSessionIsNil() {
        let other = SessionID(host: Self.host, local: "other")
        #expect(SlotStatus.of(Self.mine, in: Self.snapshot([Self.job("xcode:1", state: .running, session: other)])) == nil)
        #expect(SlotStatus.of(Self.mine, in: .empty) == nil)
    }

    @Test func ordinals() {
        let expected = [1: "1st", 2: "2nd", 3: "3rd", 4: "4th", 11: "11th", 12: "12th", 13: "13th", 21: "21st", 22: "22nd", 101: "101st", 111: "111th"]
        for (n, text) in expected { #expect(SlotStatus.ordinal(n) == text) }
    }

    @Test func ages() {
        #expect(SlotStatus.age(0) == "<1m")
        #expect(SlotStatus.age(59) == "<1m")
        #expect(SlotStatus.age(60) == "1m")
        #expect(SlotStatus.age(360) == "6m")
        #expect(SlotStatus.age(3599) == "59m")
        #expect(SlotStatus.age(3900) == "1h05m")
        #expect(SlotStatus.age(-5) == "<1m")
    }

    @Test func displayName() {
        #expect(Self.job("a:1", state: .running, worktree: "/w/snt-2").displayName == "snout/snt-2")
        #expect(Self.job("a:1", state: .running, worktree: "/").displayName == "snout")
    }

    @Test func folderNameIsTheWorktreesLastComponentElseTheProject() {
        #expect(Self.job("a:1", state: .running, worktree: "/w/snt-2").folderName == "snt-2")
        #expect(Self.job("a:1", state: .running, worktree: "/w/snt-2/").folderName == "snt-2")
        #expect(Self.job("a:1", state: .running, worktree: "/").folderName == "snout")
        #expect(Self.job("a:1", state: .running, worktree: "").folderName == "snout")
    }

    @Test func chipTextWithHourAges() throws {
        let running = SlotStatus.of(Self.mine, in: Self.snapshot([Self.job("xcode:1", state: .running, admittedAgo: 3900)]))
        #expect(running?.chipText(now: Self.now) == "Running build · 1h05m")
        let holder = Self.job("xcode:1", state: .running, worktree: "/w/snt-2", session: nil, label: "t", admittedAgo: 7200)
        let waiting = SlotStatus.of(Self.mine, in: Self.snapshot([holder, Self.job("xcode:2", state: .waiting, position: 3)]))
        #expect(waiting?.chipText(now: Self.now) == "Queued · 3rd, behind snout/snt-2 (t, 2h00m)")
    }

    @Test func longBehindLabelIsTruncated() throws {
        let long = String(repeating: "y", count: 80)
        let holder = Self.job("xcode:1", state: .running, worktree: "/w/snt-2", session: nil, label: long, admittedAgo: 120)
        let status = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([holder, Self.job("xcode:2", state: .waiting, position: 1)])))
        #expect(status.chipText(now: Self.now) == "Queued · 1st, behind snout/snt-2 (\(String(repeating: "y", count: 39))…, 2m)")
    }

    @Test func missingAdmittedAtFallsBackToEnqueuedAt() throws {
        let running = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([Self.job("xcode:1", state: .running, enqueuedAgo: 300)])))
        #expect(running.phase == .running(since: Self.now.addingTimeInterval(-300)))
        #expect(running.chipText(now: Self.now) == "Running build · 5m")
        let holder = Self.job("xcode:1", state: .running, worktree: "/w/snt-2", session: nil, label: "t", enqueuedAgo: 600)
        let waiting = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([holder, Self.job("xcode:2", state: .waiting, position: 1)])))
        #expect(waiting.chipText(now: Self.now) == "Queued · 1st, behind snout/snt-2 (t, 10m)")
    }

    @Test func compactTextLeavesOutTheHolderAndTheLabel() throws {
        let holder = Self.job("xcode:1", state: .running, worktree: "/w/snt-2", session: nil, label: "t", admittedAgo: 600)
        let waiting = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([holder, Self.job("xcode:2", state: .waiting, position: 2)])))
        #expect(waiting.compactText(now: Self.now) == "Queued · 2nd")
        let running = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([Self.job("xcode:1", state: .running, admittedAgo: 180)])))
        #expect(running.compactText(now: Self.now) == "Running · 3m")
    }

    // MARK: - Memory gate (#696)

    @Test func aMemoryHeldJobSaysSoInsteadOfItsPlace() throws {
        let holder = Self.job("xcode:1", state: .running, worktree: "/w/snt-2", session: nil, label: "test --ui", admittedAgo: 360)
        var held = Self.job("xcode:2", state: .waiting, position: 1)
        held.memoryWait = .warn
        let status = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([holder, held])))
        #expect(status.chipText(now: Self.now) == "Waiting for memory (pressure warn) while snout/snt-2 runs (test --ui, 6m)")
        #expect(status.compactText(now: Self.now) == "Waiting for memory")
        held.memoryWait = .critical
        let alone = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([held])))
        #expect(alone.chipText(now: Self.now) == "Waiting for memory (pressure critical)")
    }

    /// #815: the holder named is the folder's (`folderWait.holderID`), not the pool's first running job.
    @Test func aFolderHeldJobNamesTheJobHoldingItsFolder() throws {
        let other = Self.job("xcode:1", state: .running, worktree: "/w/other", session: nil, label: "test Core", admittedAgo: 900)
        let holder = Self.job("xcode:2", state: .running, worktree: "/w/snt-2", session: nil, label: "build", admittedAgo: 360)
        var held = Self.job("xcode:3", state: .waiting, position: 1)
        held.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "xcode:2")
        let status = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([other, holder, held])))
        #expect(status.phase == .waiting(position: 1, behind: holder))
        #expect(status.chipText(now: Self.now) == "Waiting for its build folder while snout/snt-2 runs (build, 6m)")
        #expect(status.compactText(now: Self.now) == "Waiting for build folder")
        // Held by a waiter ahead that gets in first.
        let ahead = Self.job("xcode:4", state: .waiting, position: 1, worktree: "/w/snt-2", session: nil, label: "build")
        held.position = 2
        held.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "xcode:4")
        let next = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([ahead, held])))
        #expect(next.chipText(now: Self.now) == "Waiting for its build folder, next for snout/snt-2 (build)")
        // The holder left the snapshot (cut to fit a frame): the reason alone.
        held.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "xcode:9")
        let gone = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([held])))
        #expect(gone.chipText(now: Self.now) == "Waiting for its build folder")
    }

    @Test func memoryWaitOnARunningJobIsIgnored() throws {
        var running = Self.job("xcode:1", state: .running, admittedAgo: 180)
        running.memoryWait = .critical
        let status = try #require(SlotStatus.of(Self.mine, in: Self.snapshot([running])))
        #expect(status.chipText(now: Self.now) == "Running build · 3m")
        #expect(status.compactText(now: Self.now) == "Running · 3m")
    }

    @Test func aJobsShortLabelIsItsLabelElseItsCommand() {
        #expect(Self.job("a:1", state: .waiting).shortLabel == "build")
        #expect(Self.job("a:1", state: .waiting, label: "", command: "make").shortLabel == "make")
    }
}
