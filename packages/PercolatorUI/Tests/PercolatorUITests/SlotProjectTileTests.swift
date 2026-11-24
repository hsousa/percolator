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
    @Test func theJobListFitsItsRowsUpToTheCapThenScrolls() {
        let cap = SlotQueueListMetrics.listMaxHeight
        #expect(cap >= 240 && cap <= 300)
        #expect(SlotQueueListMetrics.listHeight(content: 120) == 120)
        #expect(SlotQueueListMetrics.listHeight(content: cap + 400) == cap)
        #expect(SlotQueueListMetrics.listHeight(content: 0) == 0)
    }

    @Test func moreThanSevenRowsCutTheLastVisibleRowInHalf() {
        #expect(SlotQueueListMetrics.listHeight(content: 700, rowCount: 7) == 700)
        #expect(SlotQueueListMetrics.listHeight(content: 800, rowCount: 8) == 650)
        #expect(SlotQueueListMetrics.listHeight(content: 0, rowCount: 0) == 0)
    }
}
