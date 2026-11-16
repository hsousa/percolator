import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// Runs real git (stdin included), counting calls per subcommand; `failing` makes every call throw a transient error.
private final class CountingRunner: CommandRunning {
    struct Flake: Error {}

    private let state = Mutex<(calls: [[String]], failing: Bool)>(([], false))
    /// Runs with each call's arguments before git starts.
    private let hook = Mutex<(@Sendable ([String]) -> Void)?>(nil)

    func setHook(_ body: (@Sendable ([String]) -> Void)?) { hook.withLock { $0 = body } }
    private let base = ProcessRunner()

    var calls: [[String]] { state.withLock { $0.calls } }
    var failing: Bool {
        get { state.withLock { $0.failing } }
        set { state.withLock { $0.failing = newValue } }
    }

    func count(_ subcommand: String) -> Int { calls.filter { Git.subcommand($0) == subcommand }.count }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        try await run(executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: nil)
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?, input: Data?
    ) async throws -> CommandResult {
        let fail = state.withLock { state -> Bool in
            state.calls.append(arguments)
            return state.failing
        }
        hook.withLock { $0 }?(arguments)
        if fail { throw Flake() }
        return try await base.run(
            executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: input
        )
    }
}

private struct FilterRig {
    let temp: TempDir
    let repo: URL
    let runner: CountingRunner
    let filter: IgnoreFilter

    /// A repo ignoring `.build/` and `*.log`, with `vendor/` ignored but holding one tracked (force-added) file.
    static func make() async throws -> FilterRig {
        let temp = try TempDir()
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write(".build/\n*.log\nvendor/\n", to: ".gitignore", in: repo)
        try GitFixture.write("kept\n", to: "vendor/kept.txt", in: repo)
        try await GitFixture.git(["add", "-f", ".gitignore", "vendor/kept.txt"], in: repo)
        try await GitFixture.git(["commit", "-m", "ignore"], in: repo)
        let runner = CountingRunner()
        return FilterRig(temp: temp, repo: repo, runner: runner, filter: IgnoreFilter(root: repo, git: Git(runner: runner)))
    }

    func path(_ relative: String) -> String { repo.path + "/" + relative }
    func events(_ relative: String...) -> FileEvents { FileEvents(paths: relative.map(path)) }
}

@Suite(.timeLimit(.minutes(1))) struct IgnoreFilterTests {
    @Test func aBatchOnlyUnderAnIgnoredFolderIsDroppedAndTheNextNeedsNoGit() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        #expect(await rig.filter.isRelevant(rig.events(".build/debug/a.o", ".build/debug/b.o")) == false)
        let calls = rig.runner.calls.count
        #expect(calls > 0)
        // Deeper and new names under the cached folder: decided from the cache, no git.
        let later = rig.events(".build/debug/Module/c.o", ".build/release/d.o")
        #expect(rig.filter.cachedVerdict(later) == false)
        #expect(await rig.filter.isRelevant(later) == false)
        #expect(rig.runner.calls.count == calls)
    }

    @Test func aSourceEditIsRelevantEvenAmongIgnoredChurn() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        #expect(await rig.filter.isRelevant(rig.events(".build/a.o", "Sources/main.swift")))
        #expect(await rig.filter.isRelevant(rig.events("README.md")))
        // Cached as relevant: the same edit again needs no git.
        let calls = rig.runner.calls.count
        #expect(rig.filter.cachedVerdict(rig.events("README.md")) == true)
        #expect(rig.runner.calls.count == calls)
    }

    @Test func anIgnoredFileNameIsDroppedAtAnyDepth() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        #expect(await rig.filter.isRelevant(rig.events("build.log", "Sources/run.log")) == false)
    }

    /// git status reports changes to a tracked file inside an ignored folder: those changes count.
    @Test func aTrackedFileInsideAnIgnoredFolderStaysRelevant() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        #expect(await rig.filter.isRelevant(rig.events("vendor/kept.txt")))
        #expect(rig.filter.cachedVerdict(rig.events("vendor/kept.txt")) == true)
        // An untracked file there is still ignored (judged by its own name, not the folder's).
        #expect(await rig.filter.isRelevant(rig.events("vendor/other.bin")) == false)
    }

    @Test func rescansEmptyBatchesAndTheRootAreAlwaysRelevant() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        #expect(rig.filter.cachedVerdict(FileEvents(paths: [rig.path(".build/a.o")], rescan: true)) == true)
        #expect(rig.filter.cachedVerdict(FileEvents(paths: [])) == true)
        #expect(rig.filter.cachedVerdict(FileEvents(paths: [rig.repo.path])) == true)
        #expect(rig.runner.calls.isEmpty)
    }

    /// A HEAD, index or ref change (inside `.git` or an external git dir) or a `.gitignore` edit can change what is
    /// ignored or tracked: relevant, and the cache starts over.
    @Test func gitStateAndIgnoreRuleChangesAreRelevantAndClearTheCache() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        let build = rig.events(".build/a.o")
        #expect(await rig.filter.isRelevant(build) == false)
        #expect(rig.filter.cachedVerdict(build) == false)

        #expect(rig.filter.cachedVerdict(rig.events(".git/index")) == true)
        #expect(rig.filter.cachedVerdict(build) == nil)
        #expect(await rig.filter.isRelevant(build) == false)

        #expect(rig.filter.cachedVerdict(FileEvents(paths: ["/elsewhere/.git/worktrees/wt/HEAD"])) == true)
        #expect(rig.filter.cachedVerdict(build) == nil)
        #expect(await rig.filter.isRelevant(build) == false)

        // No longer ignored once the rule goes.
        try GitFixture.write("*.log\nvendor/\n", to: ".gitignore", in: rig.repo)
        #expect(rig.filter.cachedVerdict(rig.events(".gitignore")) == true)
        #expect(await rig.filter.isRelevant(build))
    }

    /// A transient git failure decides nothing: relevant, and nothing cached, so the next batch asks again.
    @Test func aFailingCheckIsRelevantAndCachesNothing() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        rig.runner.failing = true
        #expect(await rig.filter.isRelevant(rig.events(".build/a.o")))
        #expect(rig.filter.cachedVerdict(rig.events(".build/a.o")) == nil)
        rig.runner.failing = false
        #expect(await rig.filter.isRelevant(rig.events(".build/a.o")) == false)
    }

    /// Outside any repository git refuses (exit 128): everything counts (as before the filter) and stays cached.
    @Test func aFolderOutsideARepositoryCountsEverything() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let plain = temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let runner = CountingRunner()
        let filter = IgnoreFilter(root: plain, git: Git(runner: runner))
        let events = FileEvents(paths: [plain.path + "/build/a.o"])
        #expect(await filter.isRelevant(events))
        // Off for good: no more git.
        #expect(filter.cachedVerdict(FileEvents(paths: [plain.path + "/other.o"])) == true)
        #expect(await filter.isRelevant(FileEvents(paths: [plain.path + "/other.o"])))
        #expect(runner.count("check-ignore") == 1)
    }

    /// check-ignore refuses a whole batch holding a submodule path (exit 128): nothing is cached, so the other paths of
    /// that batch are judged again next time.
    @Test func aSubmodulePathCachesNothingForItsBatch() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        let other = try await GitFixture.makeRepository(in: rig.temp.url, name: "other")
        try await GitFixture.git(["-c", "protocol.file.allow=always", "submodule", "add", other.path, "sub"], in: rig.repo)
        #expect(await rig.filter.isRelevant(rig.events("sub/x.swift", ".build/a.o")))
        #expect(rig.filter.cachedVerdict(rig.events(".build/a.o")) == nil)
        #expect(await rig.filter.isRelevant(rig.events(".build/a.o")) == false)
    }

    /// A rescan may hide a `.gitignore` or index write: relevant, and the cache starts over.
    @Test func aRescanClearsTheCache() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        #expect(await rig.filter.isRelevant(rig.events(".build/a.o")) == false)
        #expect(rig.filter.cachedVerdict(FileEvents(paths: [], rescan: true)) == true)
        #expect(rig.filter.cachedVerdict(rig.events(".build/a.o")) == nil)
    }

    /// A rule change while check-ignore runs: that check's (older) answers are not cached.
    @Test func aClearDuringACheckDiscardsItsAnswers() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        let filter = rig.filter, gitignore = rig.events(".gitignore")
        rig.runner.setHook { arguments in
            if Git.subcommand(arguments) == "check-ignore" { _ = filter.cachedVerdict(gitignore) }
        }
        #expect(await rig.filter.isRelevant(rig.events(".build/a.o")))
        rig.runner.setHook(nil)
        #expect(rig.filter.cachedVerdict(rig.events(".build/a.o")) == nil)
    }

    /// A nested repository's files and ignore rules under a known-ignored folder (SwiftPM checkouts, `node_modules`) are
    /// dropped like any other write there, never a cache reset.
    @Test func gitFilesUnderAnIgnoredFolderAreDroppedWithoutAReset() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        #expect(await rig.filter.isRelevant(rig.events(".build/a.o")) == false)
        let count = rig.filter.cachedCount
        #expect(rig.filter.cachedVerdict(rig.events(".build/checkouts/p/.gitignore", ".build/checkouts/p/.git/HEAD")) == false)
        #expect(rig.filter.cachedCount == count)
        // Not under an ignored folder: a reset.
        #expect(rig.filter.cachedVerdict(rig.events("Sources/.gitignore")) == true)
        #expect(rig.filter.cachedCount == 0)
    }

    /// Only candidates down to each path's first ignored one are cached: files under `.build/` add nothing.
    @Test func nothingBelowAnIgnoredFolderIsCached() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        #expect(await rig.filter.isRelevant(FileEvents(paths: (0..<50).map { rig.path(".build/debug/f\($0).o") })) == false)
        #expect(rig.filter.cachedCount == 1)
    }

    /// Concurrent batches with the same unknown folder ask git once.
    @Test func concurrentBatchesShareOneCheck() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        let filter = rig.filter
        let a = rig.events(".build/a.o"), b = rig.events(".build/b.o")
        async let first = filter.isRelevant(a)
        async let second = filter.isRelevant(b)
        #expect(await [first, second] == [false, false])
        #expect(rig.runner.count("check-ignore") == 1)
    }

    /// A folder ignored by a folder-only rule is cached as that folder: a file of the same name later is asked again.
    @Test func aFolderVerdictDoesNotStickToAFileOfTheSameName() async throws {
        let rig = try await FilterRig.make()
        defer { rig.temp.remove() }
        try FileManager.default.createDirectory(at: rig.repo.appending(path: ".build"), withIntermediateDirectories: true)
        // The folder's own event: what's under it is known now, the name alone stays undecided.
        _ = await rig.filter.isRelevant(rig.events(".build"))
        #expect(rig.filter.cachedVerdict(rig.events(".build/a.o")) == false)
        try FileManager.default.removeItem(at: rig.repo.appending(path: ".build"))
        try GitFixture.write("now a file\n", to: ".build", in: rig.repo)
        #expect(rig.filter.cachedVerdict(rig.events(".build")) == nil)
        #expect(await rig.filter.isRelevant(rig.events(".build")))
    }

    @Test func theCacheStartsOverPastItsCap() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let filter = IgnoreFilter(root: repo, git: Git(), maxCached: 4)
        #expect(await filter.isRelevant(FileEvents(paths: ["a", "b", "c"].map { repo.path + "/" + $0 })))
        #expect(filter.cachedCount == 3)
        #expect(await filter.isRelevant(FileEvents(paths: ["d", "e"].map { repo.path + "/" + $0 })))
        #expect(filter.cachedCount <= 4)
    }

    @Test func candidatesAreFolderPrefixesThenTheLeaf() {
        #expect(IgnoreFilter.candidates("a/b/c.o") == ["a/", "a/b/", "a/b/c.o"])
        #expect(IgnoreFilter.candidates("c.o") == ["c.o"])
    }
}
