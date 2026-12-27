import Foundation
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SlotSessionMapperTests {
    static let host = HostID(rawValue: "t")
    static let root = "/nonexistent-percolator-slots/snout"
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "snout", path: root, isGitRepository: true)

    static func session(_ local: String, _ workspace: Workspace, status: SessionStatus = .idle, project: Project = project, age: TimeInterval = 0) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: project.id, name: local, workspace: workspace, status: status,
            agents: [], createdAt: Date(timeIntervalSince1970: 1_000 + age), lastActivityAt: Date(timeIntervalSince1970: 1_000)
        )
    }

    static func worktree(_ path: String) -> Workspace { .worktree(path: path, branch: "b", baseRef: "main", owned: true) }

    static func ticket(
        _ seq: UInt64, pool: String = "xcode", worktree: String, admitted: Bool = false, weight: Int = 1, hold: SlotsStatus.Hold? = nil
    ) -> SlotsStatus.Job {
        SlotsStatus.Job(
            seq: seq, pid: Int32(100 + seq), pool: pool, weight: weight, project: "snout", worktree: worktree, label: "build \(seq)",
            command: "xcodebuild build", enqueuedAt: Date(timeIntervalSince1970: 2_000 + Double(seq)),
            admittedAt: admitted ? Date(timeIntervalSince1970: 3_000) : nil, hold: hold
        )
    }

    static func pool(_ name: String, budget: Int, running: [SlotsStatus.Job] = [], waiting: [SlotsStatus.Job] = []) -> SlotsStatus.Pool {
        SlotsStatus.Pool(name: name, budget: budget, used: running.reduce(0) { $0 + $1.weight }, running: running, waiting: waiting)
    }

    static func store(_ pools: [SlotsStatus.Pool]) -> SlotsStatus { SlotsStatus(pools: pools) }

    @Test func aPoolKeepsCoresPerBuild() {
        let pool = SlotsStatus.Pool(name: "xcode", budget: 3, used: 0, running: [], waiting: [], coresPerBuild: "fair", cores: 18)
        let snapshot = SlotSessionMapper.map(Self.store([pool]), sessions: [], projects: [], caseInsensitive: { _ in false })
        #expect(snapshot.pools == [SlotPool(name: "xcode", budget: 3, used: 0, coresPerBuild: "fair", cores: 18)])
    }

    @Test func aWorktreeSessionBeatsItsProjectsRootSession() {
        let home = Self.session("home", .root)
        let wt = Self.session("wt", Self.worktree("\(Self.root)/.worktrees/a"))
        let snapshot = SlotSessionMapper.map(
            Self.store([Self.pool("xcode", budget: 2, running: [Self.ticket(1, worktree: "\(Self.root)/.worktrees/a/sub", admitted: true)],
                                           waiting: [Self.ticket(2, worktree: Self.root)])]),
            sessions: [home, wt], projects: [Self.project], caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.map(\.id) == ["xcode:1", "xcode:2"])
        #expect(snapshot.jobs.map(\.sessionID) == [wt.id, home.id])
        #expect(snapshot.jobs.map(\.state) == [.running, .waiting])
        #expect(snapshot.jobs.map(\.position) == [nil, 1])
        #expect(snapshot.pools == [SlotPool(name: "xcode", budget: 2, used: 1)])
        #expect(snapshot.revision == 0)
        guard let job = snapshot.jobs.first else { Issue.record("expected a job"); return }
        #expect(job.label == "build 1" && job.command == "xcodebuild build" && job.project == "snout")
        #expect(job.worktree == "\(Self.root)/.worktrees/a/sub" && job.admittedAt == Date(timeIntervalSince1970: 3_000))
    }

    @Test func aJobOutsideEveryAgentIsMarked() {
        // #1110: the matcher's outside set by job id; other jobs stay unmarked (nil, omitted on the wire).
        let wt = Self.session("wt", Self.worktree("\(Self.root)/.worktrees/a"))
        let snapshot = SlotSessionMapper.map(
            Self.store([Self.pool("xcode", budget: 1, running: [Self.ticket(1, worktree: "\(Self.root)/.worktrees/a", admitted: true)],
                                  waiting: [Self.ticket(2, worktree: "\(Self.root)/.worktrees/a")])]),
            sessions: [wt], projects: [Self.project], outsideAgents: ["xcode:2", "xcode:9"], caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.map(\.outsideAgents) == [nil, true])
    }

    @Test func theMergeQueuesJobsNameTheSessionBeingLanded() throws {
        // #1609: by the queue's worktree; the job stays no session's.
        let root = FileManager.default.temporaryDirectory.appending(path: "slot-merge-queue-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "p/ptr-queue-2"), withIntermediateDirectories: true)
        let path = root.canonicalized.appending(path: "p/ptr-queue-2").path
        let session = Self.session("s", Self.worktree("\(Self.root)/.worktrees/a"))
        func landing(_ id: String, _ local: String, _ state: QueuedLanding.State) -> QueuedLanding {
            QueuedLanding(
                id: id, sessionID: SessionID(host: Self.host, local: local), commit: "c", state: state,
                submittedAt: Date(timeIntervalSince1970: 1_000))
        }
        func jobs(_ entries: [QueuedLanding]) -> [SlotJob] {
            let queue = ProjectMergeQueue(projectID: Self.project.id, entries: entries)
            return SlotSessionMapper.map(
                Self.store([Self.pool("xcode", budget: 1, running: [Self.ticket(1, worktree: path, admitted: true)],
                                      waiting: [Self.ticket(2, worktree: path), Self.ticket(3, worktree: "\(Self.root)/.worktrees/a")])]),
                sessions: [session], projects: [Self.project],
                mergeQueue: { SlotSessionMapper.mergeQueueCheck($0, queues: [queue], root: root) }, caseInsensitive: { _ in false }
            ).jobs
        }
        let checking = jobs([landing("1", "s", .verifying), landing("2", "other", .waiting)])
        let mark = SlotMergeQueueCheck(projectID: Self.project.id, sessionID: session.id)
        #expect(checking.map(\.mergeQueue) == [mark, mark, nil])
        #expect(checking.map(\.sessionID) == [nil, nil, session.id])
        let target = SlotMergeQueueCheck(projectID: Self.project.id)
        #expect(jobs([landing("2", "other", .waiting)]).map(\.mergeQueue) == [target, target, nil], "the target branch alone")
    }

    @Test func aPastMergeQueueRunNamesTheSessionLandedThen() {
        let root = URL(fileURLWithPath: "/nonexistent-percolator-merge-queue", isDirectory: true)
        func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }
        func span(_ local: String, _ start: TimeInterval, _ end: TimeInterval?) -> MergeQueueLandingSpan {
            MergeQueueLandingSpan(projectID: Self.project.id, sessionID: SessionID(host: Self.host, local: local), start: at(start), end: end.map(at))
        }
        let queue = ProjectMergeQueue(projectID: Self.project.id)
        // "paused" began first, was paused while "b" landed, and runs again.
        let landings = [span("a", 100, 150), span("paused", 200, nil), span("b", 220, 250)]
        func check(_ path: String, _ seconds: TimeInterval?) -> SlotMergeQueueCheck? {
            SlotSessionMapper.mergeQueueCheck(path, startedAt: seconds.map(at), landings: landings, queues: [queue], root: root)
        }
        let folder = root.canonicalized.appending(path: "p").path
        #expect([120, 210, 230, 300].map { check("\(folder)/queue", $0)?.sessionID?.local } == ["a", "paused", "b", "paused"], "the name before `ptr-queue`")
        #expect(check("\(folder)/ptr-queue", 120)?.sessionID?.local == "a")
        #expect(check("\(folder)/ptr-queue-2", 120)?.sessionID?.local == "a", "a worktree since removed")
        let target = SlotMergeQueueCheck(projectID: Self.project.id)
        #expect(check("\(folder)/queue", 170) == target, "the target branch alone")
        #expect(check("\(folder)/queue", nil) == target)
        #expect(check("\(folder)/logs", 120) == nil && check("\(folder)/ptr-01", 120) == nil)
        #expect(check("/elsewhere/p/queue", 120) == nil)
    }

    @Test func eachJobCarriesTheToolCallMatchedToIt() {
        // #1101: the matcher's ids by job id; a job without one (a terminal's) carries none.
        let wt = Self.session("wt", Self.worktree("\(Self.root)/.worktrees/a"))
        let snapshot = SlotSessionMapper.map(
            Self.store([Self.pool("xcode", budget: 1, running: [Self.ticket(1, worktree: "\(Self.root)/.worktrees/a", admitted: true)],
                                  waiting: [Self.ticket(2, worktree: "\(Self.root)/.worktrees/a")])]),
            sessions: [wt], projects: [Self.project], toolUseIDs: ["xcode:1": "toolu_A", "xcode:9": "toolu_gone"],
            caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.map(\.toolUseID) == ["toolu_A", nil])
    }

    @Test func aJobOutsideEverySessionAndAPrefixThatIsNotAComponentStayUnmatched() {
        let wt = Self.session("wt", Self.worktree("/nonexistent-percolator-slots/wt"))
        let snapshot = SlotSessionMapper.map(
            Self.store([Self.pool("xcode", budget: 2, running: [],
                                           waiting: [Self.ticket(1, worktree: "/nonexistent-percolator-slots/wt2/x"), Self.ticket(2, worktree: "/elsewhere")])]),
            sessions: [wt], projects: [Self.project], caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.map(\.sessionID) == [nil, nil])
    }

    @Test func aCheckoutOfItsOwnInsideTheProjectMatchesOnlyASessionRootedExactlyThere() {
        let home = Self.session("home", .root)
        let wt = Self.session("wt", Self.worktree("\(Self.root)/.worktrees/a"))
        let outside = "\(Self.root)/.claude/worktrees/x"
        let checkouts: Set<String> = [Self.root, "\(Self.root)/.worktrees/a", outside]
        let snapshot = SlotSessionMapper.map(
            Self.store([Self.pool("xcode", budget: 2, running: [], waiting: [
                Self.ticket(1, worktree: outside), Self.ticket(2, worktree: "\(Self.root)/.worktrees/a"),
                Self.ticket(3, worktree: Self.root), Self.ticket(4, worktree: "\(Self.root)/Sources")
            ])]),
            sessions: [home, wt], projects: [Self.project], caseInsensitive: { _ in false },
            isCheckoutRoot: { checkouts.contains($0) }
        )
        #expect(snapshot.jobs.map(\.sessionID) == [nil, wt.id, home.id, home.id])
    }

    @Test func aRootPriorityLeavesOutNestedSessionsAndQueuedOwnCheckoutsButNotPlainSubdirectories() {
        let home = Self.session("home", .root)
        let wt = Self.session("wt", Self.worktree("\(Self.root)/.worktrees/a"))
        let outside = "\(Self.root)/.claude/worktrees/x"
        let checkouts: Set<String> = [Self.root, "\(Self.root)/.worktrees/a", outside, "/elsewhere/clone"]
        let nested = SlotSessionMapper.nestedRoots(
            under: Self.root, sessions: [home, wt], projects: [Self.project],
            queued: [outside, outside, "\(Self.root)/Sources", Self.root, "/elsewhere/clone"],
            caseInsensitive: { _ in false }, isCheckoutRoot: { checkouts.contains($0) }
        )
        #expect(nested == [outside, "\(Self.root)/.worktrees/a"])
    }

    @Test func anArchivedSessionIsIgnored() {
        let home = Self.session("home", .root)
        let archived = Self.session("old", Self.worktree("\(Self.root)/.worktrees/old"), status: .archived)
        let snapshot = SlotSessionMapper.map(
            Self.store([Self.pool("xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: "\(Self.root)/.worktrees/old")])]),
            sessions: [home, archived], projects: [Self.project], caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.first?.sessionID == home.id)
    }

    @Test func aSessionWhoseProjectIsUnknownIsIgnored() {
        let stray = Project(id: ProjectID(host: Self.host, local: "gone"), name: "gone", path: "/gone", isGitRepository: true)
        let orphan = Self.session("orphan", .root, project: stray)
        let snapshot = SlotSessionMapper.map(
            Self.store([Self.pool("xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: "/gone")])]),
            sessions: [orphan], projects: [Self.project], caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.first?.sessionID == nil)
    }

    @Test func positionsCountPerPoolInPoolOrder() {
        let snapshot = SlotSessionMapper.map(
            Self.store([
                Self.pool("vm", budget: 2, running: [Self.ticket(9, pool: "vm", worktree: "/x", admitted: true, weight: 2)],
                                   waiting: [Self.ticket(10, pool: "vm", worktree: "/x")]),
                Self.pool("xcode", budget: 2, running: [], waiting: [Self.ticket(3, worktree: "/x"), Self.ticket(2, worktree: "/x")]),
            ]),
            sessions: [], projects: [], caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.map(\.id) == ["vm:9", "vm:10", "xcode:3", "xcode:2"])
        #expect(snapshot.jobs.map(\.position) == [nil, 1, 1, 2])
        #expect(snapshot.pools == [SlotPool(name: "vm", budget: 2, used: 2), SlotPool(name: "xcode", budget: 2, used: 0)])
    }

    /// xcslot's holds as the wire's waits (#696, #815, #1009): a memory level, a folder with its holder's job id, a holder
    /// outside the queue; a newer level is still a memory wait, a newer kind none. Which job is held is xcslot's.
    @Test func holdsBecomeTheWaitsTheWireCarries() {
        let holds: [SlotsStatus.Hold?] = [
            .memory("critical"), .memory("later"), .folder("/dd/A", holder: 9), .outside("/dd/B", pid: 77), Hold(kind: "later"), nil,
        ]
        let xcode = Self.pool("xcode", budget: 4, waiting: holds.enumerated().map {
            Self.ticket(UInt64($0.offset + 1), worktree: "/x", hold: $0.element)
        })
        let snapshot = SlotSessionMapper.map(Self.store([xcode]), sessions: [], projects: [], caseInsensitive: { _ in false })
        #expect(snapshot.jobs.map(\.memoryWait) == [.critical, .warn, nil, nil, nil, nil])
        #expect(snapshot.jobs.map(\.folderWait) == [
            nil, nil, SlotFolderWait(folder: "/dd/A", holderID: "xcode:9"), SlotFolderWait(folder: "/dd/B", holderID: "outside:77"), nil, nil,
        ])
    }

    typealias Hold = SlotsStatus.Hold

    /// A ticket labelled as `test-vm.sh` labels both of a VM run's tickets.
    static func vmRun(_ seq: UInt64, pool: String, worktree: String = "/x", label: String = "ui vm", admitted: Bool = true) -> SlotsStatus.Job {
        var ticket = ticket(seq, pool: pool, worktree: worktree, admitted: admitted)
        ticket.label = label
        return ticket
    }

    static func vmQueue(vm: [SlotsStatus.Job] = [], vmWaiting: [SlotsStatus.Job] = [], tests: [SlotsStatus.Job] = [], testsWaiting: [SlotsStatus.Job] = []) -> SlotSnapshot {
        map(
            store([
                Self.pool("vm", budget: 2, running: vm, waiting: vmWaiting),
                Self.pool("tests", budget: 64, running: tests, waiting: testsWaiting),
            ])
        )
    }

    private static func map(_ status: SlotsStatus) -> SlotSnapshot {
        SlotSessionMapper.map(status, sessions: [], projects: [], caseInsensitive: { _ in false })
    }

    /// #963: a VM UI-test run holds a `vm` seat and, inside it, a `tests` ticket for its test step: one job.
    @Test func aVMRunsTestStepIsNotASecondJob() {
        let snapshot = Self.vmQueue(vm: [Self.vmRun(1, pool: "vm")], tests: [Self.vmRun(2, pool: "tests")])
        #expect(snapshot.jobs.map(\.id) == ["vm:1"])
        #expect(snapshot.jobs.count { $0.state == .running } == 1)
        // The pools stay as the store has them.
        #expect(snapshot.pools == [SlotPool(name: "vm", budget: 2, used: 1), SlotPool(name: "tests", budget: 64, used: 1)])
    }

    /// #1044: `xcslot vm test` labels its seat `vm <label>` and its guest test step `test <label> vm`.
    @Test func theEnginesGuestTestStepIsNotASecondJob() {
        let snapshot = Self.vmQueue(
            vm: [Self.vmRun(1, pool: "vm", label: "vm App")], tests: [Self.vmRun(2, pool: "tests", label: "test App vm")])
        #expect(snapshot.jobs.map(\.id) == ["vm:1"])
        let waiting = Self.vmQueue(
            vm: [Self.vmRun(1, pool: "vm", label: "vm App")], testsWaiting: [Self.vmRun(2, pool: "tests", label: "test App vm", admitted: false)])
        #expect(waiting.jobs.map(\.id) == ["vm:1"])
    }

    /// #1562: the step's own pool; an older `xcslot`'s step is still in `tests` (above).
    @Test func aStepInTheVMTestsPoolIsNotASecondJob() {
        func jobs(_ label: String) -> [String] {
            Self.map(Self.store([
                Self.pool("vm", budget: 2, running: [Self.vmRun(1, pool: "vm", label: "vm App")], waiting: []),
                Self.pool("vm-tests", budget: 64, running: [Self.vmRun(2, pool: "vm-tests", label: label)], waiting: []),
            ])).jobs.map(\.id)
        }
        #expect(jobs("test App vm") == ["vm:1"])
        #expect(jobs("test Other vm") == ["vm:1", "vm-tests:2"])
    }

    @Test func anotherEngineRunsStepStaysAJob() {
        let snapshot = Self.vmQueue(
            vm: [Self.vmRun(1, pool: "vm", label: "vm App")],
            tests: [
                Self.vmRun(2, pool: "tests", label: "test Other vm"), Self.vmRun(3, pool: "tests", worktree: "/y", label: "test App vm"),
                Self.vmRun(4, pool: "tests", label: "test App"),
            ])
        #expect(snapshot.jobs.map(\.id) == ["vm:1", "tests:2", "tests:3", "tests:4"])
        // A seat that isn't a test run (an image build) never takes one.
        let image = Self.vmQueue(vm: [Self.vmRun(1, pool: "vm", label: "App")], tests: [Self.vmRun(2, pool: "tests", label: "test App vm")])
        #expect(image.jobs.map(\.id) == ["vm:1", "tests:2"])
    }

    @Test func eachVMSeatAbsorbsOneTestStep() {
        let pair = Self.vmQueue(
            vm: [Self.vmRun(1, pool: "vm"), Self.vmRun(2, pool: "vm")],
            tests: [Self.vmRun(3, pool: "tests"), Self.vmRun(4, pool: "tests")]
        )
        #expect(pair.jobs.map(\.id) == ["vm:1", "vm:2"])
        let extra = Self.vmQueue(vm: [Self.vmRun(1, pool: "vm")], tests: [Self.vmRun(3, pool: "tests"), Self.vmRun(4, pool: "tests")])
        #expect(extra.jobs.map(\.id) == ["vm:1", "tests:4"])
    }

    @Test func aTestStepWithoutARunningVMSeatOfItsOwnStays() {
        let step = Self.vmRun(2, pool: "tests")
        // The seat ended (killed) and left its step behind, or there never was one.
        #expect(Self.vmQueue(tests: [step]).jobs.map(\.id) == ["tests:2"])
        #expect(Self.vmQueue(vmWaiting: [Self.vmRun(1, pool: "vm", admitted: false)], tests: [step]).jobs.map(\.id) == ["vm:1", "tests:2"])
        #expect(Self.vmQueue(vm: [Self.vmRun(1, pool: "vm", worktree: "/y")], tests: [step]).jobs.map(\.id) == ["vm:1", "tests:2"])
        #expect(Self.vmQueue(vm: [Self.vmRun(1, pool: "vm", label: "other")], tests: [step]).jobs.map(\.id) == ["vm:1", "tests:2"])
        // Only the `tests` and `vm-tests` pools hold a VM run's test step.
        let build = Self.map(Self.store([
            Self.pool("vm", budget: 2, running: [Self.vmRun(1, pool: "vm")], waiting: []),
            Self.pool("xcode", budget: 2, running: [Self.vmRun(2, pool: "xcode")], waiting: []),
        ]))
        #expect(build.jobs.map(\.id) == ["vm:1", "xcode:2"])
    }

    @Test func aFoldedWaitingTestStepLeavesNoGapInThePositions() {
        let snapshot = Self.vmQueue(
            vm: [Self.vmRun(1, pool: "vm")],
            testsWaiting: [Self.vmRun(2, pool: "tests", admitted: false), Self.vmRun(3, pool: "tests", label: "test --ios", admitted: false)]
        )
        #expect(snapshot.jobs.map(\.id) == ["vm:1", "tests:3"])
        #expect(snapshot.jobs.map(\.position) == [nil, 1])
    }

    @Test func caseIsIgnoredOnlyWhenTheVolumeIgnoresIt() {
        let wt = Self.session("wt", Self.worktree("/nonexistent-percolator-slots/Snout-WT"))
        let pools = Self.store([Self.pool("xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: "/NONEXISTENT-percolator-slots/snout-wt/App")])])
        let insensitive = SlotSessionMapper.map(pools, sessions: [wt], projects: [Self.project], caseInsensitive: { _ in true })
        #expect(insensitive.jobs.first?.sessionID == wt.id)
        let sensitive = SlotSessionMapper.map(pools, sessions: [wt], projects: [Self.project], caseInsensitive: { _ in false })
        #expect(sensitive.jobs.first?.sessionID == nil)
    }

    /// #893: no home ranks first; two root sessions of one project go to the oldest, whatever the order they come in.
    @Test func twoRootSessionsOfOneProjectPreferTheOldest() {
        let newer = Self.session("a-newer", .root, age: 10)
        let older = Self.session("z-older", .root, age: 0)
        let pools = Self.store([Self.pool("xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: Self.root)])])
        for sessions in [[newer, older], [older, newer]] {
            let snapshot = SlotSessionMapper.map(pools, sessions: sessions, projects: [Self.project], caseInsensitive: { _ in false })
            #expect(snapshot.jobs.first?.sessionID == older.id)
        }
    }

    /// #1634: a project's workspace shows no row, so it takes a job only when no other root session can.
    @Test func aWorkspaceTakesAJobOnlyWithoutAnotherRootSession() {
        let workspace = Self.session("a-ws", .root, age: 0), session = Self.session("b", .root, age: 10)
        var project = Self.project
        project.workspaceSessionID = workspace.id
        let pools = Self.store([Self.pool("xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: Self.root)])])
        for (sessions, expected) in [([workspace, session], session.id), ([workspace], workspace.id)] {
            let snapshot = SlotSessionMapper.map(pools, sessions: sessions, projects: [project], caseInsensitive: { _ in false })
            #expect(snapshot.jobs.first?.sessionID == expected)
        }
    }

    /// Same root, rank and `createdAt`: the lower id wins whatever order the sessions come in.
    @Test func anExactTieGoesToTheLowerID() {
        let b = Self.session("b", .root)
        let a = Self.session("a", .root)
        let pools = Self.store([Self.pool("xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: Self.root)])])
        for sessions in [[b, a], [a, b]] {
            let snapshot = SlotSessionMapper.map(pools, sessions: sessions, projects: [Self.project], caseInsensitive: { _ in false })
            #expect(snapshot.jobs.first?.sessionID == a.id)
        }
    }

    @Test func aSymlinkedSessionRootMatchesTheCanonicalTicketPath() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let real = temp.url.appending(path: "real", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = temp.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let wt = Self.session("wt", Self.worktree(link.path))
        let snapshot = SlotSessionMapper.map(
            Self.store([Self.pool("xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: real.path + "/App")])]),
            sessions: [wt], projects: [Self.project]
        )
        #expect(snapshot.jobs.first?.sessionID == wt.id)
    }
}
