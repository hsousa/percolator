import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SlotPresentationTests {
    static let host = HostID(rawValue: "h")
    static let mine = SessionID(host: host, local: "mine")
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func job(
        _ id: String, state: SlotJobState, position: Int? = nil, worktree: String = "/w/snt-1", session: SessionID? = mine,
        label: String = "build", weight: Int = 1, enqueuedAgo: TimeInterval = 0, admittedAgo: TimeInterval? = nil,
        pool: String = "xcode"
    ) -> SlotJob {
        SlotJob(
            id: id, pool: pool, weight: weight, state: state, position: position, project: "snout", worktree: worktree,
            sessionID: session, label: label, command: "xcodebuild", enqueuedAt: now.addingTimeInterval(-enqueuedAgo),
            admittedAt: admittedAgo.map { now.addingTimeInterval(-$0) }
        )
    }

    // MARK: Chip

    @Test func aQueuedChipIsQuietAndCarriesTheFullTextInItsLabel() throws {
        let holder = Self.job("xcode:1", state: .running, worktree: "/w/snt-2", session: nil, label: "test --ui", admittedAgo: 360)
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [holder, Self.job("xcode:2", state: .waiting, position: 2)])
        let chip = SlotChipPresentation(status: try #require(SlotStatus.of(Self.mine, in: snapshot)), now: Self.now)
        #expect(chip.text == "Queued · 2nd")
        #expect(chip.label == "Queued · 2nd, behind snout/snt-2 (test --ui, 6m)")
        #expect(!chip.isRunning)
        #expect(chip.symbol == "hourglass")
    }

    @Test func aRunningChipShowsItsAge() throws {
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [Self.job("xcode:1", state: .running, admittedAgo: 180)])
        let chip = SlotChipPresentation(status: try #require(SlotStatus.of(Self.mine, in: snapshot)), now: Self.now)
        #expect(chip.text == "Running · 3m")
        #expect(chip.label == "Running build · 3m")
        #expect(chip.isRunning)
        #expect(chip.symbol == "hammer")
    }

    @Test func aSidebarRowsLabelCarriesTheChipsFullTextAndNoneWithoutAJob() throws {
        let holder = Self.job("xcode:1", state: .running, worktree: "/w/snt-2", session: nil, label: "test --ui", admittedAgo: 360)
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [holder, Self.job("xcode:2", state: .waiting, position: 2)])
        let slot = try #require(SlotStatus.of(Self.mine, in: snapshot))
        let queued = SidebarRowText.accessibilityLabel(
            SidebarRowContent(name: "snt-1", glyph: .idle, slot: slot), provider: nil, now: Self.now
        )
        #expect(queued == "snt-1, Queued · 2nd, behind snout/snt-2 (test --ui, 6m)")
        let idle = SidebarRowText.accessibilityLabel(SidebarRowContent(name: "snt-1", glyph: .idle), provider: nil, now: Self.now)
        #expect(idle == "snt-1")
    }

    @Test func helpCarriesTheSlotLabelAndIsNilOnlyWithoutStateAndSlot() throws {
        let holder = Self.job("xcode:1", state: .running, worktree: "/w/snt-2", session: nil, label: "test --ui", admittedAgo: 360)
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [holder, Self.job("xcode:2", state: .waiting, position: 2)])
        let slot = try #require(SlotStatus.of(Self.mine, in: snapshot))
        let label = "Queued · 2nd, behind snout/snt-2 (test --ui, 6m)"
        let idle = SidebarRowContent(name: "snt-1", glyph: .idle, slot: slot)
        #expect(SidebarRowText.help(idle, now: Self.now) == label)
        let working = SidebarRowContent(name: "snt-1", glyph: .working, turnStartedAt: Self.now.addingTimeInterval(-28), slot: slot)
        #expect(SidebarRowText.help(working, now: Self.now) == "Working 28s\n\(label)")
        let stopped = SidebarRowContent(name: "snt-1", glyph: .stopped, slot: slot)
        #expect(SidebarRowText.help(stopped, now: Self.now) == "Stopped\n\(label)")
        #expect(SidebarRowText.help(SidebarRowContent(name: "snt-1", glyph: .idle), now: Self.now) == nil)
    }

    // MARK: Summary

    @Test func theSummaryCountsRunningAndWaitingAndIsNilWhenIdle() {
        #expect(SlotQueueSummary(snapshot: .empty).line == nil)
        #expect(SlotQueueSummary(snapshot: .empty).isEmpty)
        let jobs = [
            Self.job("xcode:1", state: .running), Self.job("xcode:2", state: .running),
            Self.job("xcode:3", state: .waiting), Self.job("xcode:4", state: .waiting), Self.job("xcode:5", state: .waiting),
        ]
        let summary = SlotQueueSummary(snapshot: SlotSnapshot(revision: 1, pools: [], jobs: jobs))
        #expect(summary.running == 2)
        #expect(summary.waiting == 3)
        #expect(summary.line == "2 running · 3 waiting")
        #expect(!summary.isEmpty)
    }

    // MARK: Rows

    @Test func aRunningRowIsTitledBySessionWithItsAgeTrailingAndTheLaneBelow() {
        let job = Self.job("xcode:1", state: .running, label: "test --ui", weight: 2, admittedAgo: 360)
        let row = SlotJobPresentation(job: job, sessionName: "Fix the queue", now: Self.now)
        #expect(row.title == "Fix the queue")
        #expect(row.elapsed == "6m")
        #expect(row.lane == "test --ui")
        #expect(row.state == .running)
        #expect(!row.canRunNext)
        // Everything the row leaves out is spoken: project, full lane, pool, weight, state and age.
        #expect(row.accessibilityLabel == "Fix the queue, snout, test --ui, Xcode, ×2, running 6m")
    }

    @Test func aWaitingRowAgesFromItsEnqueueAndCanRunNextOnlyWithASession() {
        for position in [1, 2, 3] {
            let job = Self.job("xcode:2", state: .waiting, position: position, enqueuedAgo: 120)
            let waiting = SlotJobPresentation(job: job, sessionName: "snt-1", now: Self.now)
            #expect(waiting.elapsed == "2m")
            #expect(waiting.state == .waiting)
            #expect(waiting.canRunNext)
            #expect(waiting.accessibilityLabel == "snt-1, snout, build, Xcode, waiting 2m")
        }
        let unmatched = SlotJobPresentation(job: Self.job("xcode:3", state: .waiting, position: 1, session: nil), sessionName: nil, now: Self.now)
        #expect(!unmatched.canRunNext)
    }

    /// #696: a job only the memory gate holds draws a memory glyph and says why; it stays a waiting row (Run Next).
    @Test func aMemoryHeldRowSaysSo() {
        var job = Self.job("xcode:2", state: .waiting, position: 1, enqueuedAgo: 120)
        let plain = SlotJobPresentation(job: job, sessionName: "snt-1", now: Self.now)
        #expect(plain.symbol == "circle.dotted")
        job.memoryWait = .critical
        let held = SlotJobPresentation(job: job, sessionName: "snt-1", now: Self.now)
        #expect(held.state == .waiting && held.canRunNext)
        #expect(held.symbol == "memorychip")
        #expect(held.accessibilityLabel == "snt-1, snout, build, Xcode, waiting 2m for memory (pressure critical)")
        let running = Self.job("xcode:1", state: .running, admittedAgo: 60)
        #expect(SlotJobPresentation(job: running, sessionName: "s", now: Self.now).symbol == nil)
    }

    @Test func aMemoryHeldChipReadsWaitingForMemory() throws {
        var held = Self.job("xcode:2", state: .waiting, position: 1)
        held.memoryWait = .warn
        let status = try #require(SlotStatus.of(Self.mine, in: SlotSnapshot(revision: 1, pools: [], jobs: [held])))
        let chip = SlotChipPresentation(status: status, now: Self.now)
        #expect(chip.text == "Waiting for memory")
        #expect(chip.label == "Waiting for memory (pressure warn)")
        #expect(chip.symbol == "memorychip" && !chip.isRunning)
    }

    /// #815: a job its build folder holds draws a folder glyph and says why; it stays a waiting row (Run Next).
    @Test func aFolderHeldRowAndChipSaySo() throws {
        var job = Self.job("xcode:2", state: .waiting, position: 1, enqueuedAgo: 120)
        job.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "xcode:1")
        let held = SlotJobPresentation(job: job, sessionName: "snt-1", now: Self.now)
        #expect(held.state == .waiting && held.canRunNext)
        #expect(held.symbol == "folder.badge.gearshape")
        #expect(held.accessibilityLabel == "snt-1, snout, build, Xcode, waiting 2m for its build folder")
        let status = try #require(SlotStatus.of(Self.mine, in: SlotSnapshot(revision: 1, pools: [], jobs: [job])))
        let chip = SlotChipPresentation(status: status, now: Self.now)
        #expect(chip.text == "Waiting for build folder")
        #expect(chip.label == "Waiting for its build folder")
        #expect(chip.symbol == "folder.badge.gearshape" && !chip.isRunning)
    }

    /// The reason a job's popover/window shows, read from the live queue snapshot.
    @Test func waitReasonComesFromTheSnapshot() {
        let holder = Self.job("xcode:1", state: .running, admittedAgo: 60)
        var folder = Self.job("xcode:2", state: .waiting, position: 1)
        folder.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "xcode:1")
        var memory = Self.job("xcode:3", state: .waiting, position: 2)
        memory.memoryWait = .warn
        let plain = Self.job("xcode:4", state: .waiting, position: 3)
        var orphan = Self.job("xcode:5", state: .waiting, position: 4)
        orphan.folderWait = SlotFolderWait(folder: "/dd/Snout-abc", holderID: "xcode:9")
        var next = Self.job("xcode:6", state: .waiting, position: 5)
        next.folderWait = SlotFolderWait(folder: "/dd/Other", holderID: "xcode:4")
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [holder, folder, memory, plain, orphan, next])
        #expect(SlotWaitReason.of(jobID: "xcode:2", in: snapshot) == .folder(holder: "snout/snt-1 (build)", running: true))
        #expect(SlotWaitReason.of(jobID: "xcode:6", in: snapshot) == .folder(holder: "snout/snt-1 (build)", running: false))
        #expect(SlotWaitReason.of(jobID: "xcode:3", in: snapshot) == .memory(.warn))
        #expect(SlotWaitReason.of(jobID: "xcode:4", in: snapshot) == nil)
        #expect(SlotWaitReason.of(jobID: "xcode:5", in: snapshot) == .folder(holder: nil, running: false))
        #expect(SlotWaitReason.of(jobID: "xcode:1", in: snapshot) == nil, "running")
        #expect(SlotWaitReason.of(jobID: "xcode:7", in: snapshot) == nil, "gone")
        #expect(SlotWaitReason.memory(.critical).symbol == "memorychip")
        #expect(SlotWaitReason.folder(holder: nil, running: false).symbol == "folder.badge.gearshape")
    }

    @Test func aRowWithoutALabelShowsItsCommand() {
        var job = Self.job("xcode:1", state: .running, admittedAgo: 5)
        job.label = ""
        job.command = "xcodebuild -scheme Percolator test"
        let row = SlotJobPresentation(job: job, sessionName: "s", now: Self.now)
        #expect(row.lane == "xcodebuild -scheme Percolator test")
        #expect(row.accessibilityLabel == "s, snout, xcodebuild -scheme Percolator test, Xcode, running <1m")
    }

    @Test func aFinishedRowFreezesItsRunTimeAndSaysHowItEnded() {
        let job = Self.job("xcode:1", state: .running, admittedAgo: 400)
        let finishedAt = Self.now.addingTimeInterval(-40)
        func row(_ finish: SlotQueueEntry.Finish) -> SlotJobPresentation {
            SlotJobPresentation(entry: SlotQueueEntry(job: job, finish: finish, finishedAt: finishedAt), sessionName: "s", now: Self.now)
        }
        #expect(row(.exit(0)).state == .succeeded)
        #expect(row(.exit(0)).elapsed == "6m")
        #expect(row(.exit(0)).accessibilityLabel == "s, snout, build, Xcode, succeeded, ran 6m")
        #expect(row(.exit(65)).state == .failed(65))
        #expect(row(.exit(65)).accessibilityLabel == "s, snout, build, Xcode, failed with exit 65, ran 6m")
        #expect(row(.pending).state == .ended)
        #expect(row(.exit(nil)).state == .ended)
        #expect(row(.pending).accessibilityLabel == "s, snout, build, Xcode, finished, ran 6m")
        #expect(!row(.pending).canRunNext)
    }

    @Test func theStateGlyphsAreMutedExceptAFailure() {
        #expect(SlotJobPresentation.State.running.symbol == nil, "running draws the spinner")
        #expect(SlotJobPresentation.State.waiting.symbol == "circle.dotted")
        #expect(SlotJobPresentation.State.succeeded.symbol == "checkmark.circle")
        #expect(SlotJobPresentation.State.failed(1).symbol == "xmark.circle")
        #expect(SlotJobPresentation.State.ended.symbol == "circle")
        #expect(SlotJobPresentation.State.failed(1).isFailure)
        #expect(!SlotJobPresentation.State.succeeded.isFailure && !SlotJobPresentation.State.ended.isFailure)
    }

    @Test func withoutASessionNameTheTitleIsTheFolderElseTheProject() {
        let cli = SlotJobPresentation(job: Self.job("xcode:1", state: .running, session: nil), sessionName: nil, now: Self.now)
        #expect(cli.title == "snt-1")
        // A session the store doesn't know (removed, another host's) and a blank name fall back the same way.
        let unknown = SlotJobPresentation(job: Self.job("xcode:2", state: .waiting), sessionName: nil, now: Self.now)
        #expect(unknown.title == "snt-1")
        let blank = SlotJobPresentation(job: Self.job("xcode:2", state: .waiting), sessionName: "  ", now: Self.now)
        #expect(blank.title == "snt-1")
        let root = SlotJobPresentation(job: Self.job("xcode:3", state: .running, worktree: "/", session: nil), sessionName: nil, now: Self.now)
        #expect(root.title == "snout")
        // The stop confirmation names the job the same way.
        #expect(SlotJobPresentation.title(Self.job("xcode:1", state: .running), sessionName: "Fix it") == "Fix it")
        #expect(SlotJobPresentation.title(Self.job("xcode:1", state: .running), sessionName: nil) == "snt-1")
    }

    @Test func aMergeQueueJobIsNamedAfterTheSessionBeingLandedAndMarked() {
        // #1609: never by its worktree's folder, "queue".
        var job = Self.job("xcode:1", state: .waiting, worktree: "/m/p/queue", session: nil)
        let host = HostID(rawValue: "h")
        job.mergeQueue = SlotMergeQueueCheck(projectID: ProjectID(host: host, local: "p"), sessionID: SessionID(host: host, local: "s"))
        #expect(job.namingSessionID == job.mergeQueue?.sessionID)
        let landing = SlotJobPresentation(job: job, sessionName: "Add Ambience", now: Self.now)
        #expect(landing.title == "Add Ambience")
        #expect(landing.lane == "Merge queue · build")
        #expect(landing.accessibilityLabel.hasPrefix("Add Ambience, Merge queue, snout, build, "))
        #expect(!landing.canRunNext)
        // The target alone, or a session this client doesn't know.
        let target = SlotJobPresentation(job: job, sessionName: nil, now: Self.now)
        #expect(target.title == "Merge queue")
        #expect(target.lane == "build")
        #expect(SlotJobPresentation.title(job, sessionName: nil) == "Merge queue")
    }

    @Test func aMergeQueueRunsPlaceNamesTheLandingNotItsFolder() {
        // #1609: job details and Recent runs.
        let host = HostID(rawValue: "h")
        let session = SessionID(host: host, local: "s")
        let check = SlotMergeQueueCheck(projectID: ProjectID(host: host, local: "p"), sessionID: session)
        let names = { (id: SessionID) in id == session ? "Add Ambience" : nil }
        let run = SlotTimelineSummary(jobID: "xcode:1", pool: "xcode", project: "snout", worktree: "/m/p/queue", ended: true, exit: 0, mergeQueue: check)
        #expect(SlotRecentRunPresentation(run: run, sessionName: names, now: Self.now).detail == "snout · Merge queue · Add Ambience · Xcode")
        #expect(SlotRecentRunPresentation(run: run, sessionName: { _ in nil }, now: Self.now).detail == "snout · Merge queue · Xcode")
        let meta = SlotTimelineMeta(pool: "xcode", seq: 1, pid: 1, project: "snout", worktree: "/m/p/queue", mergeQueue: check)
        let detail = SlotJobDetail(
            jobID: "xcode:1", phase: .live, meta: meta, events: [], linesSkipped: false, exit: nil, now: Self.now, sessionName: names)
        #expect(detail.location == "snout · Merge queue · Add Ambience")
    }

    // MARK: Lanes

    @Test func theLaneDropsTheProjectsPackagePrefixSoTheDistinguishingPartSurvives() {
        #expect(SlotLaneText.short("test PercolatorCore", project: "percolator") == "test Core")
        #expect(SlotLaneText.short("test PercolatorCore (scoped)", project: "percolator") == "test Core (scoped)")
        #expect(SlotLaneText.short("test PercolatorCore --filter Config", project: "Percolator") == "test Core --filter Config")
        #expect(SlotLaneText.short("build --ios", project: "percolator") == "build --ios")
        #expect(SlotLaneText.short("ui vm", project: "percolator") == "ui vm")
    }

    @Test func theLaneKeepsWordsThatOnlyLookLikeThePrefix() {
        // The project name alone, a lowercase continuation, another project's name and an empty project stay.
        #expect(SlotLaneText.short("test Percolator", project: "percolator") == "test Percolator")
        #expect(SlotLaneText.short("test percolatord", project: "percolator") == "test percolatord")
        #expect(SlotLaneText.short("test SnoutCore", project: "percolator") == "test SnoutCore")
        #expect(SlotLaneText.short("test PercolatorCore", project: "") == "test PercolatorCore")
        #expect(SlotLaneText.short("", project: "percolator") == "")
        #expect(SlotLaneText.short("a  b", project: "p") == "a  b", "spacing is kept")
    }

    @Test func threeVariantsOfOnePackageLaneStayDistinguishable() {
        let labels = ["test PercolatorCore", "test PercolatorCore (scoped)", "test PercolatorCore --filter Slot"]
        let lanes = labels.map { label in
            var job = Self.job("xcode:1", state: .running, label: label, admittedAgo: 5)
            job.project = "percolator"
            return SlotJobPresentation(job: job, sessionName: "s", now: Self.now).lane
        }
        #expect(lanes == ["test Core", "test Core (scoped)", "test Core --filter Slot"])
    }

    // MARK: Meters

    @Test func aPoolMeterSaysHowMuchOfItsBudgetIsInUse() {
        let pool = SlotPoolPresentation(pool: SlotPool(name: "xcode", budget: 4, used: 3))
        #expect(pool.title == "xcode")
        #expect(pool.text == "3 of 4")
        #expect(pool.fraction == 0.75)
        #expect(pool.accessibilityLabel == "Xcode, 3 of 4")
        #expect(SlotPoolPresentation(pool: SlotPool(name: "vm", budget: 2, used: 5)).fraction == 1)
        #expect(SlotPoolPresentation(pool: SlotPool(name: "vm", budget: 0, used: 0)).fraction == 0)
    }

    @Test func aRunHeavierThanTheBudgetReadsFull() {
        let pool = SlotPoolPresentation(pool: SlotPool(name: "xcode", budget: 3, used: 64))
        #expect(pool.text == "3 of 3")
        #expect(pool.fraction == 1)
        #expect(pool.accessibilityLabel == "Xcode, 3 of 3")
    }

    @Test func onlyPoolsThatGateAdmissionAreMetered() {
        let pools = ["xcode", "tests", "vm", "screen", "android"].map { SlotPool(name: $0, budget: 2, used: 0) }
        #expect(SlotPoolPresentation.metered(pools).map(\.title) == ["xcode", "vm"])
        #expect(SlotPoolPresentation.metered([]).isEmpty)
    }

    @Test func anEmptyMeterDrawsNoFill() {
        #expect(UsageMeter.fillWidth(fraction: 0, width: 120) == 0)
        #expect(UsageMeter.fillWidth(fraction: 0.5, width: 120) == 60)
        #expect(UsageMeter.fillWidth(fraction: 2, width: 120) == 120)
        #expect(UsageMeter.fillWidth(fraction: -1, width: 120) == 0)
    }
}

@Suite(.timeLimit(.minutes(1))) struct SlotPoolNameTests {
    @Test func displayNames() {
        #expect(SlotPoolPresentation.displayName(forPool: "xcode") == "Xcode")
        #expect(SlotPoolPresentation.displayName(forPool: "vm") == "VMs")
        #expect(SlotPoolPresentation.displayName(forPool: "vm-tests") == "VM tests")
        #expect(SlotPoolPresentation.displayName(forPool: "android") == "Android")
        #expect(SlotPoolPresentation.displayName(forPool: "my-pool") == "My-pool")
        #expect(SlotPoolPresentation.displayName(forPool: "") == "")
    }
}

@Suite(.timeLimit(.minutes(1))) struct SlotPoolTagTests {
    @Test func aRowSpeaksItsPoolsDisplayName() {
        let now = SlotPresentationTests.now
        let row = SlotJobPresentation(job: SlotPresentationTests.job("vm:1", state: .running, admittedAgo: 5, pool: "vm"), sessionName: nil, now: now)
        #expect(row.accessibilityLabel == "snt-1, snout, build, VMs, running <1m")
    }

    @Test func aPoolMeterShowsTheDisplayNameButKeepsTheRawTitle() {
        let pool = SlotPoolPresentation(pool: SlotPool(name: "vm", budget: 2, used: 1))
        #expect(pool.title == "vm" && pool.displayTitle == "VMs")
    }
}
