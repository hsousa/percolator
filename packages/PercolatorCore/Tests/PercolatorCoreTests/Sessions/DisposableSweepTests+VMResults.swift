import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The built-in rule over `xcslot vm test` results (#1044, ADR 0029): every managed checkout, no project config.
extension DisposableSweepTests {
    static let results = ".build/xcslot-vm/results"

    /// A project whose committed `.gitignore` holds `ignore`, with no `.percolator.json` unless `config` is given.
    private func vmProject(_ f: ManagerFixture, ignore: String = ".build/\n", config: String? = nil) async throws -> Project {
        try GitFixture.write(ignore, to: ".gitignore", in: f.repo)
        try await GitFixture.git(["add", ".gitignore"], in: f.repo)
        try await GitFixture.git(["commit", "-m", "ignore"], in: f.repo)
        if let config { try GitFixture.write(config, to: ".percolator.json", in: f.repo) }
        return try await f.manager.addProject(path: f.repo.path)
    }

    /// Runs 1...count in `checkout`, a higher number newer.
    private func runs(_ count: Int, in checkout: URL) throws -> [URL] {
        try (1...count).map { index in
            let folder = checkout.appending(path: "\(Self.results)/20261127-1200\(index)-\(index)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appending(path: "payload"))
            try FileManager.default.setAttributes(
                [.modificationDate: ManagerFixture.now.addingTimeInterval(Double(index - 100) * 60)], ofItemAtPath: folder.path
            )
            return folder
        }
    }

    private func left(_ folders: [URL]) -> [Int] {
        folders.enumerated().filter { FileManager.default.fileExists(atPath: $0.element.path) }.map { $0.offset + 1 }
    }

    private func sweep(_ f: ManagerFixture, _ project: Project) async {
        await f.manager.runDisposableSweep(project.id)
    }

    private func usage(_ f: ManagerFixture, _ project: Project, session: SessionID? = nil) async throws -> DiskCheckoutUsage {
        let usage = try await f.manager.diskUsage(DiskUsageParams(projectID: project.id, refresh: true, sessionID: session))
        return try #require(usage.checkouts.first)
    }

    @Test func vmResultsArePrunedWithNoConfigKeepingFive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await vmProject(f)
        let folders = try runs(7, in: f.repo)
        // Not a run folder: the glob leaves it.
        let other = f.repo.appending(path: "\(Self.results)/notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

        await sweep(f, project)
        #expect(left(folders) == [3, 4, 5, 6, 7])
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func aProjectRuleWithTheSameGlobReplacesTheBuiltInOne() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await vmProject(
            f, config: #"{"disk": {"disposable": [{"glob": ".build/xcslot-vm/results/[0-9]*-*", "keep": 6}]}}"#)
        let folders = try runs(7, in: f.repo)

        await sweep(f, project)
        #expect(left(folders) == [2, 3, 4, 5, 6, 7], "the project keeps more than the built-in rule would")
    }

    /// The person's `XCSLOT_VM_RESULTS_KEEP` holds for the daemon too; an invalid one is xcslot's 5.
    @Test(arguments: [("6", [2, 3, 4, 5, 6, 7]), ("0", [3, 4, 5, 6, 7]), ("x", [3, 4, 5, 6, 7])])
    func theKeepVariableSetsHowManyVMResultsStay(value: String, kept: [Int]) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await vmProject(f)
        await f.manager.setVMResultsKeepSetting { value }
        let folders = try runs(7, in: f.repo)

        await sweep(f, project)
        #expect(left(folders) == kept)
    }

    /// A project rule over the results or a folder holding them still deletes what it gave up before the built-in rule.
    @Test(arguments: [
        (#"{"glob": ".build/*", "olderThanDays": 1}"#, [Int]()),
        (#"{"glob": ".build/xcslot-vm/results/*", "keep": 1}"#, [7]),
    ])
    func theBuiltInKeepNeverHoldsWhatAProjectRuleGivesUp(rule: String, kept: [Int]) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await vmProject(f, config: #"{"disk": {"disposable": [\#(rule)]}}"#)
        let folders = try runs(7, in: f.repo)
        try FileManager.default.setAttributes(
            [.modificationDate: ManagerFixture.now.addingTimeInterval(-3 * 86_400)],
            ofItemAtPath: f.repo.appending(path: ".build/xcslot-vm").path)

        await sweep(f, project)
        #expect(left(folders) == kept)
    }

    /// A project rule that keeps a folder leaves the built-in retention inside it.
    @Test func vmResultsAreStillPrunedInsideAFolderAProjectRuleKeeps() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await vmProject(f, config: #"{"disk": {"disposable": [{"glob": ".build/*", "keep": 1}]}}"#)
        let folders = try runs(7, in: f.repo)

        await sweep(f, project)
        #expect(left(folders) == [3, 4, 5, 6, 7])
    }

    @Test func aRunningVMResultStays() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await vmProject(f)
        let folders = try runs(7, in: f.repo)
        try Data("\(getpid())\n".utf8).write(to: folders[0].appending(path: ".running"))
        try FileManager.default.setAttributes(
            [.modificationDate: ManagerFixture.now.addingTimeInterval(-99 * 60)], ofItemAtPath: folders[0].path)

        await sweep(f, project)
        #expect(left(folders) == [1, 3, 4, 5, 6, 7])
    }

    @Test func unignoredVMResultsStayAndUsageSaysSo() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await vmProject(f, ignore: "out/\n")
        let folders = try runs(7, in: f.repo)
        let home = try await f.rootSession(in: project.id).id

        await sweep(f, project)
        #expect(left(folders) == [1, 2, 3, 4, 5, 6, 7])
        let person = try await usage(f, project)
        #expect(person.vmResultsNotIgnored == true && person.disposableBytes == 0)
        #expect(try await usage(f, project, session: home).vmResultsNotIgnored == true)
    }

    @Test func usageAndAPruneCountVMResultsWithNoConfig() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await vmProject(f)
        let home = try await f.rootSession(in: project.id).id
        let empty = try await usage(f, project, session: home)
        #expect(empty.disposablePaths == nil, "no project rules and nothing to delete: not an empty list")
        #expect(empty.vmResultsNotIgnored == nil)
        let folders = try runs(6, in: f.repo)

        let person = try await usage(f, project)
        #expect(person.disposableBytes > 0 && person.vmResultsNotIgnored == nil)
        #expect(try await usage(f, project, session: home).disposablePaths == ["\(Self.results)/\(folders[0].lastPathComponent)"])
        let dry = try await f.manager.diskReclaim(DiskReclaimParams(projectID: project.id, dryRun: true))
        #expect(dry.entries.map(\.item) == [DiskReclaimItem(kind: .automatic)])
        let pruned = try await f.manager.diskReclaim(
            DiskReclaimParams(projectID: project.id, dryRun: false, items: [DiskReclaimItem(kind: .automatic)], sessionID: home))
        #expect(pruned.entries.map(\.outcome) == [.removed])
        #expect(left(folders) == [2, 3, 4, 5, 6])
        // The person's own run, with nothing left to give up.
        let again = try await f.manager.diskReclaim(
            DiskReclaimParams(projectID: project.id, dryRun: false, items: [DiskReclaimItem(kind: .automatic)]))
        #expect(again.entries.map(\.outcome) == [.skipped])
    }
}
