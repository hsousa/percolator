import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `disk.disposable` applied to one checkout (#801): retention, what git says, symlinks, `.running`.
@Suite(.timeLimit(.minutes(1))) struct DisposableSweeperTests {
    static let now = Date(timeIntervalSince1970: 1_792_000_000)
    static let day: TimeInterval = 86_400

    struct Rig {
        let temp: TempDir
        let repo: URL
        let sweeper = DisposableSweeper(now: { DisposableSweeperTests.now })

        static func make(ignore: String = "results/\nbuild/\n*.log\n") async throws -> Rig {
            let temp = try TempDir()
            let repo = try await GitFixture.makeRepository(in: temp.url)
            try GitFixture.write(ignore, to: ".gitignore", in: repo)
            try await GitFixture.git(["add", ".gitignore"], in: repo)
            try await GitFixture.git(["commit", "-m", "ignore"], in: repo)
            return Rig(temp: temp, repo: repo)
        }

        /// A folder `relative` holding one file, its mtime `daysAgo` before `now`.
        func folder(_ relative: String, daysAgo: Double) throws {
            let url = repo.appending(path: relative, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url.appending(path: "payload"))
            try age(relative, daysAgo: daysAgo)
        }

        func file(_ relative: String, daysAgo: Double) throws {
            try GitFixture.write("x", to: relative, in: repo)
            try age(relative, daysAgo: daysAgo)
        }

        func age(_ relative: String, daysAgo: Double) throws {
            let date = DisposableSweeperTests.now.addingTimeInterval(-daysAgo * DisposableSweeperTests.day)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: repo.appending(path: relative).path)
        }

        func exists(_ relative: String) -> Bool {
            var info = stat()
            return lstat(repo.appending(path: relative).path, &info) == 0
        }

        func sweep(
            _ rules: [DisposableRule], protected: [String] = [], copy: [String] = [], link: [String] = []
        ) async -> [String] {
            await sweeper.sweep(checkout: repo, rules: rules, protected: protected, needs: NeededPaths(copy: copy, link: link))
        }
    }

    /// #1044: a project rule with a built-in's glob replaces it; any other glob adds to it.
    @Test func projectRulesOverrideTheBuiltInOneByGlob() {
        #expect(DisposableRule.effective([]) == [DisposableRule.vmResults])
        #expect(DisposableRule.vmResults.check() == .success([".build", "xcslot-vm", "results", "[0-9]*-*"]))
        let own = DisposableRule(glob: DisposableRule.vmResults.glob, olderThanDays: 3)
        #expect(DisposableRule.effective([own]) == [own])
        let other = DisposableRule(glob: ".build/*", olderThanDays: 3)
        #expect(DisposableRule.effective([other]) == [DisposableRule.vmResults, other])
    }

    /// #1044: only a built-in rule's unignored matches are reported.
    @Test func aPlanSaysWhenTheBuiltInRuleMatchedWhatGitDoesntIgnore() async throws {
        let rig = try await Rig.make(ignore: "out/\n")
        defer { rig.temp.remove() }
        try rig.folder(".build/xcslot-vm/results/1-1", daysAgo: 3)
        try rig.folder("loose/a", daysAgo: 3)
        // Retention would keep it anyway: nothing to say.
        #expect(await !rig.sweeper.plan(checkout: rig.repo, rules: DisposableRule.builtIns, needs: .environmentFiles).vmResultsNotIgnored)
        for run in 2...6 { try rig.folder(".build/xcslot-vm/results/\(run)-\(run)", daysAgo: 3) }
        let builtIn = await rig.sweeper.plan(checkout: rig.repo, rules: DisposableRule.builtIns, needs: .environmentFiles)
        #expect(builtIn.vmResultsNotIgnored && builtIn.targets.isEmpty)
        let own = await rig.sweeper.plan(checkout: rig.repo, rules: [DisposableRule(glob: "loose/*", olderThanDays: 1)], needs: .environmentFiles)
        #expect(!own.vmResultsNotIgnored && own.targets.isEmpty)
        try GitFixture.write(".build/\n", to: ".gitignore", in: rig.repo)
        let ignored = await rig.sweeper.plan(checkout: rig.repo, rules: DisposableRule.builtIns, needs: .environmentFiles)
        #expect(!ignored.vmResultsNotIgnored)
    }

    @Test func keepKeepsTheNewestMatches() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/a", daysAgo: 3)
        try rig.folder("results/b", daysAgo: 2)
        try rig.folder("results/c", daysAgo: 1)

        let deleted = await rig.sweep([DisposableRule(glob: "results/*", keep: 2)])
        #expect(deleted == ["results/a"])
        #expect(!rig.exists("results/a") && rig.exists("results/b") && rig.exists("results/c"))
    }

    @Test func olderThanDaysDeletesOnlyOldMatches() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/old", daysAgo: 10)
        try rig.folder("results/new", daysAgo: 2)

        let deleted = await rig.sweep([DisposableRule(glob: "results/*", olderThanDays: 7)])
        #expect(deleted == ["results/old"])
        #expect(rig.exists("results/new"))
    }

    @Test func keepAndOlderThanDaysBothHaveToAgree() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/a", daysAgo: 30)
        try rig.folder("results/b", daysAgo: 20)
        try rig.folder("results/c", daysAgo: 3)
        try rig.folder("results/d", daysAgo: 1)

        // keep 1 gives up a, b, c; older than 7 days only a and b.
        let deleted = await rig.sweep([DisposableRule(glob: "results/*", keep: 1, olderThanDays: 7)])
        #expect(deleted == ["results/a", "results/b"])
        #expect(rig.exists("results/c") && rig.exists("results/d"))
    }

    @Test func aPathAnotherRuleKeepsIsKept() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/a", daysAgo: 3)
        try rig.folder("results/b", daysAgo: 2)

        let deleted = await rig.sweep([
            DisposableRule(glob: "results/*", olderThanDays: 1), DisposableRule(glob: "results/a", keep: 1),
        ])
        #expect(deleted == ["results/b"])
        #expect(rig.exists("results/a"))
    }

    @Test func aFolderHoldingWhatAnotherRuleKeepsIsKept() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/run1", daysAgo: 10)
        try rig.file("results/run1/latest.log", daysAgo: 10)
        try rig.age("results/run1", daysAgo: 10)
        try rig.folder("results/run2", daysAgo: 10)

        let deleted = await rig.sweep([
            DisposableRule(glob: "results/*", olderThanDays: 1), DisposableRule(glob: "results/*/latest.log", keep: 1),
        ])
        #expect(deleted == ["results/run2"])
        #expect(rig.exists("results/run1/latest.log"))
    }

    @Test func percolatorsOwnFilesAreNeverDisposable() async throws {
        let rig = try await Rig.make(ignore: ".percolator.local.json\n.percolator/\nresults/\n")
        defer { rig.temp.remove() }
        try rig.file(".percolator.local.json", daysAgo: 10)
        try rig.folder(".percolator", daysAgo: 10)
        try rig.folder("results/a", daysAgo: 10)

        let deleted = await rig.sweep([
            DisposableRule(glob: ".percolator.local.json", olderThanDays: 1), DisposableRule(glob: ".percolator", olderThanDays: 1),
            DisposableRule(glob: ".percolator/*", olderThanDays: 1), DisposableRule(glob: "results/*", olderThanDays: 1),
        ])
        #expect(deleted == ["results/a"])
        #expect(rig.exists(".percolator.local.json") && rig.exists(".percolator/payload"))
    }

    @Test func nothingInsideAnotherCheckoutIsMatched() async throws {
        let rig = try await Rig.make(ignore: "vendor/\nresults/\n")
        defer { rig.temp.remove() }
        // An unregistered nested repo (its own `.git`) and a known checkout (`protected`) under ignored folders.
        try rig.folder("vendor/lib/results/a", daysAgo: 10)
        try FileManager.default.createDirectory(at: rig.repo.appending(path: "vendor/lib/.git"), withIntermediateDirectories: true)
        try rig.folder("results/wt/results/a", daysAgo: 10)
        let known = rig.repo.appending(path: "results/wt").path

        let deleted = await rig.sweep(
            [DisposableRule(glob: "vendor/*/results/*", olderThanDays: 1), DisposableRule(glob: "results/wt/results/*", olderThanDays: 1)],
            protected: [known]
        )
        #expect(deleted.isEmpty)
        #expect(rig.exists("vendor/lib/results/a") && rig.exists("results/wt/results/a"))
    }

    @Test func aCheckoutOrLiveRunDeepInsideAMatchKeepsIt() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/repo/deep", daysAgo: 10)
        try FileManager.default.createDirectory(at: rig.repo.appending(path: "results/repo/deep/.git"), withIntermediateDirectories: true)
        try rig.age("results/repo", daysAgo: 10)
        try rig.folder("results/run/step", daysAgo: 10)
        try GitFixture.write("\(getpid())\n", to: "results/run/step/.running", in: rig.repo)
        try rig.age("results/run", daysAgo: 10)
        try rig.folder("results/plain/step", daysAgo: 10)
        try rig.age("results/plain", daysAgo: 10)

        #expect(await rig.sweep([DisposableRule(glob: "results/*", olderThanDays: 1)]) == ["results/plain"])
        #expect(rig.exists("results/repo/deep") && rig.exists("results/run/step/.running"))
    }

    /// A SwiftPM scratch folder (`.build/coverage`) holds a clone of each dependency: they never keep it.
    @Test func swiftPMsDependencyClonesDontKeepABuildFolder() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        func git(_ relative: String) throws {
            try FileManager.default.createDirectory(at: rig.repo.appending(path: relative + "/.git"), withIntermediateDirectories: true)
        }
        try git("build/coverage/checkouts/Dep")
        try git("build/coverage/checkouts/Dep/vendor/submodule")
        try git("build/coverage/ios/SourcePackages/checkouts/Dep")
        try GitFixture.write("{}", to: "build/coverage/workspace-state.json", in: rig.repo)
        try GitFixture.write("{}", to: "build/coverage/ios/SourcePackages/workspace-state.json", in: rig.repo)
        // No workspace state beside `checkouts`: someone's own clones.
        try git("build/own/checkouts/Mine")
        // A checkout elsewhere in a scratch folder.
        try git("build/mixed/work")
        try GitFixture.write("{}", to: "build/mixed/workspace-state.json", in: rig.repo)
        // A live run inside a dependency still counts.
        try git("build/live/checkouts/Dep")
        try GitFixture.write("{}", to: "build/live/workspace-state.json", in: rig.repo)
        try GitFixture.write("\(getpid())\n", to: "build/live/checkouts/Dep/.running", in: rig.repo)
        for name in ["coverage", "own", "mixed", "live"] { try rig.age("build/" + name, daysAgo: 10) }

        #expect(await rig.sweep([DisposableRule(glob: "build/*", olderThanDays: 3)]) == ["build/coverage"])
        #expect(rig.exists("build/own/checkouts/Mine/.git") && rig.exists("build/mixed/work/.git") && rig.exists("build/live"))
    }

    @Test func aFolderSwappedForALinkAfterMatchingIsNotDeletedThroughIt() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/run", daysAgo: 10)
        #expect(DisposableSweeper.matches(of: ["results", "run"], in: rig.repo).map(\.relative) == ["results/run"])
        // Between matching and deleting, `results` becomes a link to a folder outside holding a `run` of its own.
        let outside = rig.temp.url.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside.appending(path: "run"), withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: rig.repo.appending(path: "results"))
        try FileManager.default.createSymbolicLink(at: rig.repo.appending(path: "results"), withDestinationURL: outside)

        #expect(!DisposableSweeper.delete("results/run", of: DisposableSweeper.Plan(root: rig.repo)))
        #expect(FileManager.default.fileExists(atPath: outside.appending(path: "run").path))
    }

    @Test func trackedAndUntrackedUnignoredMatchesAreNeverTouched() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        // Ignored folder holding a force-added tracked file; an unignored untracked file; a tracked file the glob matches.
        try rig.folder("results/tracked", daysAgo: 10)
        try await GitFixture.git(["add", "-f", "results/tracked/payload"], in: rig.repo)
        try await GitFixture.git(["commit", "-m", "tracked"], in: rig.repo)
        try rig.age("results/tracked", daysAgo: 10)
        try rig.folder("scratch/untracked", daysAgo: 10)
        try rig.file("README.md", daysAgo: 10)
        try rig.folder("results/ignored", daysAgo: 10)

        let deleted = await rig.sweep([
            DisposableRule(glob: "results/*", olderThanDays: 1), DisposableRule(glob: "scratch/*", olderThanDays: 1),
            DisposableRule(glob: "README.md", olderThanDays: 1), DisposableRule(glob: "results", olderThanDays: 1),
        ])
        #expect(deleted == ["results/ignored"])
        #expect(rig.exists("results/tracked/payload") && rig.exists("scratch/untracked") && rig.exists("README.md"))
    }

    @Test func symlinksAreNeverFollowedNorDeleted() async throws {
        let rig = try await Rig.make(ignore: "results/\nbuild/\nlinked\n")
        defer { rig.temp.remove() }
        // A target outside the checkout reached through a link; a link that is itself a match.
        let outside = rig.temp.url.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside.appending(path: "victim"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: Self.now.addingTimeInterval(-30 * Self.day)], ofItemAtPath: outside.appending(path: "victim").path
        )
        try FileManager.default.createSymbolicLink(at: rig.repo.appending(path: "linked"), withDestinationURL: outside)
        try rig.folder("build/real", daysAgo: 30)
        try FileManager.default.createSymbolicLink(at: rig.repo.appending(path: "results"), withDestinationURL: rig.repo.appending(path: "build"))
        // The links themselves old enough, so only their being links keeps them.
        var old = [timeval(tv_sec: Int(Self.now.timeIntervalSince1970 - 30 * Self.day), tv_usec: 0)]
        old.append(old[0])
        for link in ["linked", "results"] { #expect(lutimes(rig.repo.appending(path: link).path, old) == 0) }

        let deleted = await rig.sweep([
            DisposableRule(glob: "linked/*", olderThanDays: 1), DisposableRule(glob: "linked", olderThanDays: 1),
            DisposableRule(glob: "results/*", olderThanDays: 1),
        ])
        #expect(deleted.isEmpty)
        #expect(rig.exists("linked") && rig.exists("results") && rig.exists("build/real"))
        #expect(FileManager.default.fileExists(atPath: outside.appending(path: "victim").path))
    }

    @Test func aLiveRunningMarkerKeepsItsFolderADeadOneDoesNot() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/live", daysAgo: 10)
        try GitFixture.write("\(getpid())\n", to: "results/live/.running", in: rig.repo)
        try rig.age("results/live", daysAgo: 10)
        try rig.folder("results/dead", daysAgo: 10)
        // Above any macOS pid (kern.maxproc caps them well below): kill(2) answers ESRCH.
        try GitFixture.write("99999999\n", to: "results/dead/.running", in: rig.repo)
        try rig.age("results/dead", daysAgo: 10)
        try rig.folder("results/garbled", daysAgo: 10)
        try GitFixture.write("not a pid", to: "results/garbled/.running", in: rig.repo)
        try rig.age("results/garbled", daysAgo: 10)

        let deleted = await rig.sweep([DisposableRule(glob: "results/*", olderThanDays: 1)])
        #expect(deleted == ["results/dead", "results/garbled"])
        #expect(rig.exists("results/live"))
    }

    @Test func aMatchHoldingACheckoutIsKept() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("build/nested", daysAgo: 10)
        try FileManager.default.createDirectory(at: rig.repo.appending(path: "build/nested/.git"), withIntermediateDirectories: true)
        try rig.age("build/nested", daysAgo: 10)
        try rig.folder("build/holder/inner", daysAgo: 10)
        try rig.age("build/holder", daysAgo: 10)
        try rig.folder("build/plain", daysAgo: 10)

        let deleted = await rig.sweep(
            [DisposableRule(glob: "build/*", olderThanDays: 1)], protected: [rig.repo.appending(path: "build/holder/inner").path]
        )
        #expect(deleted == ["build/plain"])
        #expect(rig.exists("build/nested") && rig.exists("build/holder/inner"))
    }

    @Test func hiddenEntriesNeedALiteralDot() async throws {
        let rig = try await Rig.make(ignore: "results/\n")
        defer { rig.temp.remove() }
        try rig.folder("results/.hidden", daysAgo: 10)
        try rig.folder("results/shown", daysAgo: 10)

        #expect(await rig.sweep([DisposableRule(glob: "results/*", olderThanDays: 1)]) == ["results/shown"])
        #expect(await rig.sweep([DisposableRule(glob: "results/.*", olderThanDays: 1)]) == ["results/.hidden"])
    }

    @Test func refusedRulesDeleteNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/a", daysAgo: 10)
        let outside = rig.temp.url.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let deleted = await rig.sweep([
            DisposableRule(glob: "../outside", olderThanDays: 0), DisposableRule(glob: outside.path, olderThanDays: 0),
            DisposableRule(glob: "results/*"),
        ])
        #expect(deleted.isEmpty)
        #expect(rig.exists("results/a") && FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func matchesGitDoesNotIgnoreAtAllDeleteNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        // check-ignore ignores none of them (exit 1).
        try rig.folder("scratch/a", daysAgo: 10)
        #expect(await rig.sweep([DisposableRule(glob: "scratch/*", olderThanDays: 1)]).isEmpty)
        #expect(rig.exists("scratch/a"))
    }

    /// Fails `ls-files`, runs everything else.
    struct FailingLsFiles: CommandRunning {
        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
        ) async throws -> CommandResult {
            try await run(executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: nil)
        }

        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?, input: Data?
        ) async throws -> CommandResult {
            if Git.subcommand(arguments) == "ls-files" { return CommandResult(status: 128, stdout: "", stderr: "fatal: refused") }
            return try await ProcessRunner().run(
                executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: input
            )
        }
    }

    @Test func aFailedTrackedCheckDeletesNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/a", daysAgo: 10)
        let sweeper = DisposableSweeper(git: Git(runner: FailingLsFiles()), now: { Self.now })
        #expect(await sweeper.sweep(checkout: rig.repo, rules: [DisposableRule(glob: "results/*", olderThanDays: 1)], needs: .environmentFiles).isEmpty)
        #expect(rig.exists("results/a"))
    }

    @Test func aMatchThatCantBeDeletedIsLeftAndTheRestGo() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/locked/inner", daysAgo: 10)
        try rig.age("results/locked", daysAgo: 10)
        try rig.folder("results/free", daysAgo: 10)
        // A read-only folder: its entries can't be unlinked, so removing it fails part-way.
        let locked = rig.repo.appending(path: "results/locked").path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }

        let deleted = await rig.sweep([DisposableRule(glob: "results/*", olderThanDays: 1)])
        #expect(deleted == ["results/free"])
        #expect(rig.exists("results/locked/inner"))
    }

    @Test func outsideARepositoryNothingIsDeleted() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "plain/results/a", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sweeper = DisposableSweeper(now: { Self.now })
        let deleted = await sweeper.sweep(
            checkout: temp.url.appending(path: "plain"), rules: [DisposableRule(glob: "results/*", olderThanDays: 1)], needs: .environmentFiles
        )
        #expect(deleted.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aPlanDeletesNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/old", daysAgo: 10)
        try rig.folder("results/new", daysAgo: 1)

        let plan = await rig.sweeper.plan(checkout: rig.repo, rules: [DisposableRule(glob: "results/*", olderThanDays: 7)], needs: .environmentFiles)
        #expect(plan.root == rig.repo.canonicalized)
        #expect(plan.targets == ["results/old"])
        #expect(rig.exists("results/old") && rig.exists("results/new"))
    }

    @Test func ignoringRetentionPlansEveryEligibleMatch() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/old", daysAgo: 10)
        try rig.folder("results/new", daysAgo: 1)
        try rig.file("tracked.log", daysAgo: 10)
        try await GitFixture.git(["add", "-f", "tracked.log"], in: rig.repo)

        let plan = await rig.sweeper.plan(
            checkout: rig.repo, rules: [DisposableRule(glob: "results/*", keep: 5), DisposableRule(glob: "*.log", keep: 1)],
            needs: .environmentFiles, ignoringRetention: true)
        // Still only what git ignores: retention is the only rule set aside.
        #expect(plan.targets == ["results/new", "results/old"])
    }

    @Test func aMatchInsideAnotherIsPlannedButMeasuredOnce() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/run/inner", daysAgo: 10)
        try rig.age("results/run", daysAgo: 10)

        let rules = [DisposableRule(glob: "results/*", olderThanDays: 7), DisposableRule(glob: "results/*/*", olderThanDays: 7)]
        let plan = await rig.sweeper.plan(checkout: rig.repo, rules: rules, needs: .environmentFiles)
        #expect(plan.targets == ["results/run", "results/run/inner"])
        #expect(DisposableSweeper.outermost(plan.targets, caseInsensitive: false) == ["results/run"])
        #expect(await rig.sweep(rules) == ["results/run"])
        #expect(!rig.exists("results/run"))
    }

    @Test func anOuterMatchKeptAtDeleteTimeLeavesItsInnerOnesToGo() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/run/inner", daysAgo: 10)
        try "\(getpid())\n".write(to: rig.repo.appending(path: "results/run/.running"), atomically: true, encoding: .utf8)
        try rig.age("results/run", daysAgo: 10)

        let rules = [DisposableRule(glob: "results/*", olderThanDays: 7), DisposableRule(glob: "results/*/*", olderThanDays: 7)]
        #expect(await rig.sweep(rules) == ["results/run/inner"])
        #expect(rig.exists("results/run/.running"))
    }

    @Test func outermostKeepsWholeComponentParentsOnly() {
        #expect(DisposableSweeper.outermost(["a/b/c", "a/b-c", "a/b", "a/bc/d", "x"], caseInsensitive: false) == ["a/b", "a/b-c", "a/bc/d", "x"])
        #expect(DisposableSweeper.outermost(["A/b", "a/B/c", "a/b"], caseInsensitive: true).count == 1)
        #expect(DisposableSweeper.outermost(["A/b", "a/B/c"], caseInsensitive: false) == ["A/b", "a/B/c"])
        #expect(DisposableSweeper.outermost([], caseInsensitive: false).isEmpty)
    }

    @Test func noValidRuleMeansAnEmptyPlan() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/old", daysAgo: 10)
        let plan = await rig.sweeper.plan(checkout: rig.repo, rules: [DisposableRule(glob: "../x", olderThanDays: 1)], needs: .environmentFiles)
        #expect(plan.targets.isEmpty)
        #expect(plan.root == rig.repo.canonicalized)
    }
}
