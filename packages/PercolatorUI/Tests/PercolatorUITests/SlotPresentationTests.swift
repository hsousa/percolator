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

    @Test func aRunningRowIsTitledBySessionWithTheProjectInItsDetail() {
        let job = Self.job("xcode:1", state: .running, label: "test --ui", weight: 2, admittedAgo: 360)
        let row = SlotJobPresentation(job: job, sessionName: "Fix the queue", now: Self.now)
        #expect(row.title == "Fix the queue")
        #expect(row.detail == "snout · test --ui · running 6m")
        #expect(row.multiplier == "×2")
        #expect(row.isRunning)
        #expect(!row.canRunNext)
        #expect(row.accessibilityLabel == "Fix the queue, snout · test --ui · running 6m, Xcode, ×2")
    }

    @Test func aWaitingRowHasNoPositionAndCanRunNextOnlyWithASession() {
        for position in [1, 2, 3] {
            let job = Self.job("xcode:2", state: .waiting, position: position, enqueuedAgo: 120)
            let waiting = SlotJobPresentation(job: job, sessionName: "snt-1", now: Self.now)
            #expect(waiting.detail == "snout · build · waiting 2m")
            #expect(waiting.canRunNext)
        }
        let unmatched = SlotJobPresentation(job: Self.job("xcode:3", state: .waiting, position: 1, session: nil), sessionName: nil, now: Self.now)
        #expect(!unmatched.canRunNext)
    }

    @Test func aWeightOfOneHasNoMultiplier() {
        let row = SlotJobPresentation(job: Self.job("xcode:1", state: .running, admittedAgo: 5), sessionName: "s", now: Self.now)
        #expect(row.multiplier == nil)
        #expect(!row.detail.contains("×"))
        #expect(row.accessibilityLabel == "s, snout · build · running <1m, Xcode")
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

    @Test func aPoolMeterSaysHowMuchOfItsBudgetIsInUse() {
        let pool = SlotPoolPresentation(pool: SlotPool(name: "xcode", budget: 4, used: 3))
        #expect(pool.title == "xcode")
        #expect(pool.text == "3 of 4")
        #expect(pool.fraction == 0.75)
        #expect(pool.accessibilityLabel == "Xcode, 3 of 4")
        #expect(SlotPoolPresentation(pool: SlotPool(name: "vm", budget: 2, used: 5)).fraction == 1)
        #expect(SlotPoolPresentation(pool: SlotPool(name: "vm", budget: 0, used: 0)).fraction == 0)
    }

    // MARK: Status bar

    @Test func theStatusBarShowsTheSessionsSlotOnlyWhenItHasOne() throws {
        let agent = Agent(id: AgentID(host: Self.host, local: "a"), conversationID: nil, previousConversationIDs: [])
        func model(_ slot: SlotStatus?) -> StatusBarModel {
            StatusBarModel(
                StatusBarModel.Input(
                    agent: agent, projectDefaults: nil, catalog: [], usage: nil, accountName: "", limitActive: false, slot: slot),
                now: Self.now)
        }
        #expect(model(nil).slotText == nil)
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [Self.job("xcode:1", state: .waiting, position: 1)])
        #expect(model(SlotStatus.of(Self.mine, in: snapshot)).slotText == "Queued · 1st")
    }
}

@Suite(.timeLimit(.minutes(1))) struct SlotPoolNameTests {
    @Test func displayNames() {
        #expect(SlotPoolPresentation.displayName(forPool: "xcode") == "Xcode")
        #expect(SlotPoolPresentation.displayName(forPool: "vm") == "VMs")
        #expect(SlotPoolPresentation.displayName(forPool: "android") == "Android")
        #expect(SlotPoolPresentation.displayName(forPool: "my-pool") == "My-pool")
        #expect(SlotPoolPresentation.displayName(forPool: "") == "")
    }
}

@Suite(.timeLimit(.minutes(1))) struct SlotPoolTagTests {
    @Test func jobsAreTaggedWithTheirPoolsDisplayName() {
        let now = SlotPresentationTests.now
        let row = SlotJobPresentation(job: SlotPresentationTests.job("vm:1", state: .running, admittedAgo: 5, pool: "vm"), sessionName: nil, now: now)
        #expect(row.accessibilityLabel == "\(row.title), \(row.detail), VMs")
        #expect(SlotJobPresentation(job: SlotPresentationTests.job("vm:1", state: .running, admittedAgo: 5, pool: "vm"), sessionName: nil, now: now).poolTag == "VMs")
        #expect(SlotJobPresentation(job: SlotPresentationTests.job("xcode:1", state: .running, admittedAgo: 5), sessionName: nil, now: now).poolTag == "Xcode")
    }

    @Test func aPoolMeterShowsTheDisplayNameButKeepsTheRawTitle() {
        let pool = SlotPoolPresentation(pool: SlotPool(name: "vm", budget: 2, used: 1))
        #expect(pool.title == "vm" && pool.displayTitle == "VMs")
    }
}
