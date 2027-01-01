import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Which project's tile a queue row shows (#746): the job's session's project, else the one project named like the job's,
/// else the default folder tile.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotProjectTileTests {
    static let host = HostID(rawValue: "h")
    static let percolator = ProjectID(host: host, local: "p1")
    static let snout = ProjectID(host: host, local: "p2")

    static func project(_ id: ProjectID, _ name: String, icon: ResolvedProjectIcon? = nil) -> Project {
        Project(id: id, name: name, path: "/src/\(name)", isGitRepository: true, settings: ProjectSettings(resolvedIcon: icon))
    }

    static func job(project: String) -> SlotJob {
        SlotJob(
            id: "xcode:1", pool: "xcode", weight: 1, state: .running, project: project, worktree: "/w", label: "build",
            command: "xcodebuild", enqueuedAt: Date(timeIntervalSince1970: 0))
    }

    static let projects = [
        project(percolator, "Percolator", icon: .symbol("hammer")), project(snout, "snout"),
    ]

    @Test func theSessionsProjectWins() {
        let tile = SlotProjectTile.resolve(job: Self.job(project: "snout"), sessionProject: Self.percolator, projects: Self.projects)
        #expect(tile.project == Self.percolator)
        #expect(tile.icon == .symbol("hammer"))
        #expect(tile.tint == nil, "a project without a tint shows the gray tile")
        #expect(tile.name == "Percolator")
    }

    @Test func withoutASessionTheOneProjectNamedLikeTheJobsIsUsedIgnoringCase() {
        let tile = SlotProjectTile.resolve(job: Self.job(project: "percolator"), sessionProject: nil, projects: Self.projects)
        #expect(tile.project == Self.percolator)
        #expect(tile.icon == .symbol("hammer"))
    }

    /// #902: a project named after its app still is the folder's.
    @Test func withoutASessionTheJobsFolderFindsARenamedProject() {
        var renamed = Self.project(Self.snout, "goose-alarm")
        renamed.name = "Goose Alarm"
        let tile = SlotProjectTile.resolve(job: Self.job(project: "goose-alarm"), sessionProject: nil, projects: [Self.projects[0], renamed])
        #expect(tile.project == Self.snout)
        #expect(tile.name == "Goose Alarm")
    }

    @Test func noMatchOrAnAmbiguousNameIsTheDefaultTileNamedByTheJob() {
        let none = SlotProjectTile.resolve(job: Self.job(project: "other"), sessionProject: nil, projects: Self.projects)
        #expect(none == SlotProjectTile(project: nil, name: "other", icon: .default, tint: nil))
        let twins = Self.projects + [Self.project(ProjectID(host: Self.host, local: "p3"), "SNOUT")]
        #expect(SlotProjectTile.resolve(job: Self.job(project: "snout"), sessionProject: nil, projects: twins).project == nil)
        // A session whose project this client doesn't know falls back to the name.
        let gone = ProjectID(host: Self.host, local: "gone")
        #expect(SlotProjectTile.resolve(job: Self.job(project: "snout"), sessionProject: gone, projects: Self.projects).project == Self.snout)
    }

    @Test func anImageIconCarriesItsBytesOnlyWhenTheHostHasThem() {
        let projects = [Self.project(Self.snout, "snout", icon: .image(path: "logo.png", token: "t1"))]
        let data = Data([1, 2, 3])
        let withBytes = SlotProjectTile.resolve(
            job: Self.job(project: "snout"), sessionProject: nil, projects: projects, imageData: { $1 == "t1" ? data : nil })
        #expect(withBytes.icon == .image("t1"))
        #expect(withBytes.image == ProjectTileImage(project: Self.snout, data: data))
        let without = SlotProjectTile.resolve(job: Self.job(project: "snout"), sessionProject: nil, projects: projects)
        #expect(without.image == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct SlotQueueListMetricsTests {
    /// `n` uniform rows' natural height.
    private static func rows(_ n: Int) -> CGFloat { n == 0 ? 0 : CGFloat(n) * 44 - 8 }

    private static func split(_ jobs: Int, _ simulators: Int) -> [CGFloat] {
        let heights = SlotQueueListMetrics.split(jobs: rows(jobs), simulators: rows(simulators))
        return [heights.jobs, heights.simulators]
    }

    @Test func aLoneSectionFitsItsRowsUpToTheCapThenScrolls() {
        let cap = SlotQueueListMetrics.listMaxHeight
        #expect(cap == 260)
        #expect(Self.split(3, 0) == [Self.rows(3), 0])
        #expect(Self.split(30, 0) == [cap, 0])
        #expect(Self.split(0, 30) == [0, cap])
        #expect(Self.split(0, 0) == [0, 0])
    }

    @Test func bothSectionsShowThreeRowsAndAShortOneLendsItsSpace() {
        #expect(Self.split(3, 3) == [Self.rows(3), Self.rows(3)])
        #expect(Self.split(5, 6) == [130, 130])
        // 1 job leaves room for 5 simulator rows, and the other way round.
        #expect(Self.split(1, 8) == [36, 224])
        #expect(224 >= Self.rows(5))
        #expect(Self.split(8, 1) == [224, 36])
        #expect(Self.split(1, 2) == [36, 80])
    }

    /// The old list switched from its content height to a row-count cap, shrinking (and for one frame jumping) as a row
    /// was added: the heights now follow the measured rows alone, so they never shrink or step by more than a row.
    @Test func addingARowNeverShrinksTheListOrStepsMoreThanARow() {
        for simulators in [0, 1, 4, 12] {
            for jobs in 0..<20 {
                let before = Self.split(jobs, simulators)
                let after = Self.split(jobs + 1, simulators)
                let step = (after[0] + after[1]) - (before[0] + before[1])
                #expect(step >= 0 && step <= 44, "\(jobs) jobs, \(simulators) sims: stepped \(step)")
                #expect(after[0] >= before[0], "\(jobs) jobs, \(simulators) sims")
                #expect(after[0] + after[1] <= SlotQueueListMetrics.listMaxHeight)
            }
        }
    }
}
