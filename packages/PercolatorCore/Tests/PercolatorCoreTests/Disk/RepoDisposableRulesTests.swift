import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// This repo's own `disk.disposable` (#807): the rules in the root `.percolator.json` load without issues and, under the
/// repo's real `.gitignore`, delete what `scripts/retention.sh` prunes and never the warm builds.
@Suite(.timeLimit(.minutes(1))) struct RepoDisposableRulesTests {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Disk
        .deletingLastPathComponent() // PercolatorCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PercolatorCore
        .deletingLastPathComponent() // packages
        .deletingLastPathComponent()

    /// A temp git repo holding copies of the root `.gitignore` and `.percolator.json`, and the rules it loads.
    private static func makeRepo(in temp: TempDir) async throws -> (repo: URL, rules: [DisposableRule], issues: [ConfigIssue]) {
        let repo = try await GitFixture.makeRepository(in: temp.url)
        for name in [".gitignore", ConfigLoader.repositoryFileName] {
            try FileManager.default.copyItem(at: repoRoot.appending(path: name), to: repo.appending(path: name))
        }
        try await GitFixture.git(["add", ".gitignore", ConfigLoader.repositoryFileName], in: repo)
        try await GitFixture.git(["commit", "-m", "repo config"], in: repo)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        // Trusted, as on the person's Mac: the file holds the merge queue's commands (#1594).
        let loader = ConfigLoader(paths: paths)
        let local = ConfigLoader.LocalLayer.person(approvedHash: nil)
        let hash = loader.loadWithTrust(repositoryRoot: repo, localLayer: local, approvedHash: nil).trust.hash
        let loaded = loader.loadWithTrust(repositoryRoot: repo, localLayer: local, approvedHash: hash)
        return (repo, loaded.config.disposable, loaded.issues)
    }

    @Test func theRepoRulesLoadWithoutIssues() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (_, rules, issues) = try await Self.makeRepo(in: temp)
        #expect(issues.isEmpty)
        #expect(!rules.isEmpty)
        for rule in rules {
            guard case .success = rule.check() else {
                Issue.record("refused: \(rule.glob)")
                continue
            }
        }
    }

    @Test func theRepoRulesPruneRunOutputAndStaleBuildsOnly() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, rules, _) = try await Self.makeRepo(in: temp)
        let now = Date(timeIntervalSince1970: 1_792_000_000)
        let fileManager = FileManager.default

        /// Creates `relative` (a folder holding a file, or a file) and dates it `daysAgo` before `now`.
        func make(_ relative: String, daysAgo: Double, folder: Bool = true, marker: String? = nil) throws {
            let url = repo.appending(path: relative)
            if folder {
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url.appending(path: "payload"))
                if let marker { try Data(marker.utf8).write(to: url.appending(path: DisposableSweeper.runningMarker)) }
            } else {
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url)
            }
            try fileManager.setAttributes([.modificationDate: now.addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: url.path)
        }

        // Seven stamped VM results (newest last), the oldest one still running: five newest kept, the running one too.
        for run in 1...7 {
            try make(
                ".build/vm-results/2026110\(run)-101010-vm\(run)", daysAgo: Double(30 - run),
                marker: run == 1 ? "\(ProcessInfo.processInfo.processIdentifier)\n" : nil
            )
        }
        try make(".build/vm-results/notes", daysAgo: 90)
        // Seven perf runs: bundle, trace, trace log, summary.
        for run in 1...7 {
            let stem = ".build/perf/2026110\(run)-101010-idle"
            try make(stem + ".xcresult", daysAgo: Double(30 - run))
            try make(stem + ".trace", daysAgo: Double(30 - run))
            try make(stem + ".trace.log", daysAgo: Double(30 - run), folder: false)
            try make(stem + ".txt", daysAgo: Double(30 - run), folder: false)
        }
        try make(".build/perf/DerivedData", daysAgo: 90)
        try make(".build/vm-derived", daysAgo: 90)
        try make(".build/bench/20261101-101010/work", daysAgo: 2)
        try make(".build/bench/20261102-101010/work", daysAgo: 0.1)
        try make(".build/bench/20261101-101010/logs", daysAgo: 90)
        for package in ["PercolatorCore", "PercolatorUI"] {
            let old = package == "PercolatorCore"
            for name in ["coverage", "index-build", "diff-coverage"] {
                try make("packages/\(package)/.build/\(name)", daysAgo: old ? 20 : 2)
            }
            try make("packages/\(package)/.build/arm64-apple-macosx", daysAgo: 90)
        }
        // Coverage builds go sooner than indexes and profiles.
        for name in ["coverage", "index-build", "diff-coverage"] { try make("packages/PercolatorClient/.build/\(name)", daysAgo: 4) }
        // Mac release builds: the two newest stay, like everything else in there.
        for (version, age) in [("26.5", 9.0), ("26.6-beta.1", 6), ("26.6-beta.4", 1)] { try make("build/release/\(version)", daysAgo: age) }
        for name in ["SourcePackages", "SourcePackages-ios", "archives", "logs", "ios-26.5"] { try make("build/release/\(name)", daysAgo: 90) }
        try make("tools/ProjectFormatCheck/.build/index-build", daysAgo: 20)
        try make("tools/ProjectFormatCheck/.build/coverage", daysAgo: 20)
        try make("tools/ProjectFormatCheck/.build/arm64-apple-macosx", daysAgo: 90)

        let deleted = await DisposableSweeper(now: { now }).sweep(checkout: repo, rules: rules, needs: .environmentFiles)

        let perf = [1, 2].flatMap { run in
            [".xcresult", ".trace", ".trace.log"].map { ".build/perf/2026110\(run)-101010-idle" + $0 }
        }
        #expect(deleted == ([
            ".build/vm-results/20261102-101010-vm2",
            ".build/bench/20261101-101010/work",
            "build/release/26.5",
            "packages/PercolatorClient/.build/coverage",
            "packages/PercolatorCore/.build/coverage",
            "packages/PercolatorCore/.build/diff-coverage",
            "packages/PercolatorCore/.build/index-build",
            "tools/ProjectFormatCheck/.build/coverage",
            "tools/ProjectFormatCheck/.build/index-build",
        ] + perf).sorted())
        for kept in [
            ".build/vm-results/20261101-101010-vm1", ".build/vm-results/notes", ".build/perf/20261101-101010-idle.txt",
            ".build/perf/DerivedData", ".build/vm-derived", ".build/bench/20261101-101010/logs",
            "packages/PercolatorCore/.build/arm64-apple-macosx", "packages/PercolatorUI/.build/coverage",
            "packages/PercolatorClient/.build/index-build", "packages/PercolatorClient/.build/diff-coverage",
            "build/release/26.6-beta.1", "build/release/26.6-beta.4", "build/release/SourcePackages",
            "build/release/SourcePackages-ios", "build/release/archives", "build/release/logs", "build/release/ios-26.5",
            "tools/ProjectFormatCheck/.build/arm64-apple-macosx",
        ] {
            #expect(fileManager.fileExists(atPath: repo.appending(path: kept).path), "\(kept)")
        }
    }
}
