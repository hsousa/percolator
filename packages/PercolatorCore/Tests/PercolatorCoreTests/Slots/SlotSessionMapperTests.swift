import Foundation
import PercolatorProtocol
import Slots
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

    static func ticket(_ seq: UInt64, pool: String = "xcode", worktree: String, admitted: Bool = false, weight: Int = 1) -> Ticket {
        Ticket(
            seq: seq, pid: Int32(100 + seq), pool: pool, weight: weight, project: "snout", worktree: worktree, label: "build \(seq)",
            command: "xcodebuild build", enqueuedAt: Date(timeIntervalSince1970: 2_000 + Double(seq)),
            admittedAt: admitted ? Date(timeIntervalSince1970: 3_000) : nil
        )
    }

    static func store(_ pools: [StoreSnapshot.Pool]) -> StoreSnapshot { StoreSnapshot(pools: pools) }

    @Test func aWorktreeSessionBeatsItsProjectsRootSession() {
        let home = Self.session("home", .root)
        let wt = Self.session("wt", Self.worktree("\(Self.root)/.worktrees/a"))
        let snapshot = SlotSessionMapper.map(
            Self.store([StoreSnapshot.Pool(name: "xcode", budget: 2, running: [Self.ticket(1, worktree: "\(Self.root)/.worktrees/a/sub", admitted: true)],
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

    @Test func aJobOutsideEverySessionAndAPrefixThatIsNotAComponentStayUnmatched() {
        let wt = Self.session("wt", Self.worktree("/nonexistent-percolator-slots/wt"))
        let snapshot = SlotSessionMapper.map(
            Self.store([StoreSnapshot.Pool(name: "xcode", budget: 2, running: [],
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
            Self.store([StoreSnapshot.Pool(name: "xcode", budget: 2, running: [], waiting: [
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
            Self.store([StoreSnapshot.Pool(name: "xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: "\(Self.root)/.worktrees/old")])]),
            sessions: [home, archived], projects: [Self.project], caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.first?.sessionID == home.id)
    }

    @Test func aSessionWhoseProjectIsUnknownIsIgnored() {
        let stray = Project(id: ProjectID(host: Self.host, local: "gone"), name: "gone", path: "/gone", isGitRepository: true)
        let orphan = Self.session("orphan", .root, project: stray)
        let snapshot = SlotSessionMapper.map(
            Self.store([StoreSnapshot.Pool(name: "xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: "/gone")])]),
            sessions: [orphan], projects: [Self.project], caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.first?.sessionID == nil)
    }

    @Test func positionsCountPerPoolInPoolOrder() {
        let snapshot = SlotSessionMapper.map(
            Self.store([
                StoreSnapshot.Pool(name: "vm", budget: 2, running: [Self.ticket(9, pool: "vm", worktree: "/x", admitted: true, weight: 2)],
                                   waiting: [Self.ticket(10, pool: "vm", worktree: "/x")]),
                StoreSnapshot.Pool(name: "xcode", budget: 2, running: [], waiting: [Self.ticket(3, worktree: "/x"), Self.ticket(2, worktree: "/x")]),
            ]),
            sessions: [], projects: [], caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.map(\.id) == ["vm:9", "vm:10", "xcode:3", "xcode:2"])
        #expect(snapshot.jobs.map(\.position) == [nil, 1, 1, 2])
        #expect(snapshot.pools == [SlotPool(name: "vm", budget: 2, used: 2), SlotPool(name: "xcode", budget: 2, used: 0)])
    }

    /// #696: exactly the waiting jobs `Admission.decide` holds for memory carry the level; budget waits and running don't.
    @Test func memoryHeldJobsCarryThePoolsLevel() {
        let now = Date(timeIntervalSince1970: 2_010)
        let xcode = StoreSnapshot.Pool(
            name: "xcode", budget: 3, running: [Self.ticket(1, worktree: "/x", admitted: true)],
            waiting: [Self.ticket(2, worktree: "/x", weight: 3), Self.ticket(3, worktree: "/x"), Self.ticket(4, worktree: "/x")], memory: .critical
        )
        let vm = StoreSnapshot.Pool(
            name: "vm", budget: 2, running: [Self.ticket(5, pool: "vm", worktree: "/x", admitted: true)],
            waiting: [Self.ticket(6, pool: "vm", worktree: "/x")], memory: .warn
        )
        let tests = StoreSnapshot.Pool(
            name: "tests", budget: 2, running: [Self.ticket(7, pool: "tests", worktree: "/x", admitted: true)],
            waiting: [Self.ticket(8, pool: "tests", worktree: "/x")]
        )
        let snapshot = SlotSessionMapper.map(
            Self.store([xcode, vm, tests]), sessions: [], projects: [], now: now, caseInsensitive: { _ in false }
        )
        #expect(snapshot.jobs.map(\.id) == ["xcode:1", "xcode:2", "xcode:3", "xcode:4", "vm:5", "vm:6", "tests:7", "tests:8"])
        #expect(snapshot.jobs.map(\.memoryWait) == [nil, nil, .critical, .critical, nil, .warn, nil, nil])
    }

    /// #815: a waiting job whose build folder a running job (or a waiter ahead admitted first) holds names the folder and
    /// that job; other waiters and running jobs carry none, and the folder hold wins over the memory gate.
    @Test func folderHeldJobsNameTheFolderAndItsHolder() {
        let now = Date(timeIntervalSince1970: 2_010)
        func on(_ folder: String?, _ ticket: Ticket) -> Ticket {
            var ticket = ticket
            ticket.buildFolder = folder
            return ticket
        }
        let xcode = StoreSnapshot.Pool(
            name: "xcode", budget: 4, running: [on("/dd/A", Self.ticket(1, worktree: "/x", admitted: true))],
            waiting: [
                on("/dd/A", Self.ticket(2, worktree: "/x")), on("/dd/B", Self.ticket(3, worktree: "/x")),
                on("/dd/B", Self.ticket(4, worktree: "/x")), on(nil, Self.ticket(5, worktree: "/x")),
            ],
            memory: .warn
        )
        let snapshot = SlotSessionMapper.map(Self.store([xcode]), sessions: [], projects: [], now: now, caseInsensitive: { _ in false })
        #expect(snapshot.jobs.map(\.folderWait) == [
            nil, SlotFolderWait(folder: "/dd/A", holderID: "xcode:1"), nil, SlotFolderWait(folder: "/dd/B", holderID: "xcode:3"), nil,
        ])
        #expect(snapshot.jobs.map(\.memoryWait) == [nil, nil, .warn, nil, .warn])
    }

    @Test func caseIsIgnoredOnlyWhenTheVolumeIgnoresIt() {
        let wt = Self.session("wt", Self.worktree("/nonexistent-percolator-slots/Snout-WT"))
        let pools = Self.store([StoreSnapshot.Pool(name: "xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: "/NONEXISTENT-percolator-slots/snout-wt/App")])])
        let insensitive = SlotSessionMapper.map(pools, sessions: [wt], projects: [Self.project], caseInsensitive: { _ in true })
        #expect(insensitive.jobs.first?.sessionID == wt.id)
        let sensitive = SlotSessionMapper.map(pools, sessions: [wt], projects: [Self.project], caseInsensitive: { _ in false })
        #expect(sensitive.jobs.first?.sessionID == nil)
    }

    /// #893: no home ranks first; two root sessions of one project go to the oldest, whatever the order they come in.
    @Test func twoRootSessionsOfOneProjectPreferTheOldest() {
        let newer = Self.session("a-newer", .root, age: 10)
        let older = Self.session("z-older", .root, age: 0)
        let pools = Self.store([StoreSnapshot.Pool(name: "xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: Self.root)])])
        for sessions in [[newer, older], [older, newer]] {
            let snapshot = SlotSessionMapper.map(pools, sessions: sessions, projects: [Self.project], caseInsensitive: { _ in false })
            #expect(snapshot.jobs.first?.sessionID == older.id)
        }
    }

    /// Same root, rank and `createdAt`: the lower id wins whatever order the sessions come in.
    @Test func anExactTieGoesToTheLowerID() {
        let b = Self.session("b", .root)
        let a = Self.session("a", .root)
        let pools = Self.store([StoreSnapshot.Pool(name: "xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: Self.root)])])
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
            Self.store([StoreSnapshot.Pool(name: "xcode", budget: 1, running: [], waiting: [Self.ticket(1, worktree: real.path + "/App")])]),
            sessions: [wt], projects: [Self.project]
        )
        #expect(snapshot.jobs.first?.sessionID == wt.id)
    }
}
