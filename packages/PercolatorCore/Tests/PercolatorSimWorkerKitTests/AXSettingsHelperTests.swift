import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PercolatorSimWorkerKit

private let udid = "7E1A2B3C-0000-4000-8000-000000000001"

/// Scripted `CommandRunning`: records every call; `xcrun clang` writes the `-o` file like a compiler would.
private final class FakeRunner: CommandRunning, @unchecked Sendable {
    struct Call: Equatable { var executable: String; var args: [String]; var timeout: Duration }
    private let lock = NSLock()
    private var recorded: [Call] = []
    var sdkPath = "/SDK/iPhoneSimulator.sdk"
    var sdkVersion = "27.2"
    var sdkBuild = "24B8118"
    var sdkFails = false
    var compileStatus: Int32 = 0
    var compileDelay: Duration = .zero
    var leaveBinaryOnFailure = false
    var spawnStdout = "reduceMotion=on\n"
    var spawnStatus: Int32 = 0
    var versionFails = false
    var spawnError: CommandError?
    var compileError: CommandError?
    private var finishedCompiles = 0

    var calls: [Call] { lock.lock(); defer { lock.unlock() }; return recorded }
    var compileCalls: [Call] { calls.filter { $0.args.contains("clang") } }
    var compilesFinished: Int { lock.lock(); defer { lock.unlock() }; return finishedCompiles }
    var sdkPathQueries: Int { calls.filter { $0.args.contains("--show-sdk-path") }.count }
    var spawnCalls: [Call] { calls.filter { $0.args.first == "simctl" } }

    private func record(_ call: Call) { lock.lock(); recorded.append(call); lock.unlock() }

    func run(_ executable: String, _ args: [String], timeout: Duration) async throws -> CommandResult {
        record(Call(executable: executable, args: args, timeout: timeout))
        if args.contains("--show-sdk-path") { return sdkFails ? CommandResult(status: 1) : CommandResult(status: 0, stdout: sdkPath + "\n") }
        if args.contains("--show-sdk-version") { return versionFails ? CommandResult(status: 1) : CommandResult(status: 0, stdout: sdkVersion + "\n") }
        if args.contains("--show-sdk-build-version") { return CommandResult(status: 0, stdout: sdkBuild + "\n") }
        if args.contains("clang") {
            if compileDelay > .zero { try await Task.sleep(for: compileDelay) }
            if let compileError { throw compileError }
            lock.withLock { finishedCompiles += 1 }
            if let index = args.firstIndex(of: "-o"), compileStatus == 0 || leaveBinaryOnFailure {
                try Data("bin".utf8).write(to: URL(fileURLWithPath: args[index + 1]))
            }
            return CommandResult(status: compileStatus, stderr: compileStatus == 0 ? "" : "error: boom\n")
        }
        if let spawnError { throw spawnError }
        return CommandResult(status: spawnStatus, stdout: spawnStdout, stderr: spawnStatus == 0 ? "" : "device not booted\n")
    }
}

private func makeDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("axhelper-\(UUID().uuidString)/cache", isDirectory: true)
}

/// Injectable monotonic clock for the negative-cache TTL.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private let base = ContinuousClock.now
    private var offset: Duration = .zero
    var now: ContinuousClock.Instant { lock.lock(); defer { lock.unlock() }; return base + offset }
    func advance(_ by: Duration) { lock.lock(); offset += by; lock.unlock() }
}

private func makeHelper(_ runner: FakeRunner, dir: URL = makeDir(), source: String = "src", clock: TestClock = TestClock()) -> AXSettingsHelper {
    AXSettingsHelper(runner: runner, cacheDirectory: dir, source: source, now: { clock.now })
}

private let sdk = SDKIdentity(path: "/SDK/a.sdk", version: "27.2", build: "1")

@Suite(.timeLimit(.minutes(1))) struct AXSettingsHelperTests {
    @Test func firstCallCompilesSecondHitsCache() async throws {
        let runner = FakeRunner()
        let helper = makeHelper(runner)
        let first = try await helper.ensureBuilt(sdk: sdk)
        let second = try await helper.ensureBuilt(sdk: sdk)
        #expect(first == second)
        #expect(runner.compileCalls.count == 1)
        #expect(FileManager.default.isExecutableFile(atPath: first.path))
    }

    @Test func cacheSurvivesANewHelperInstance() async throws {
        let runner = FakeRunner()
        let dir = makeDir()
        _ = try await makeHelper(runner, dir: dir).ensureBuilt(sdk: sdk)
        _ = try await makeHelper(runner, dir: dir).ensureBuilt(sdk: sdk)
        #expect(runner.compileCalls.count == 1)
    }

    @Test func changedSDKIdentityRecompiles() async throws {
        let runner = FakeRunner()
        let helper = makeHelper(runner)
        let a = try await helper.ensureBuilt(sdk: sdk)
        let b = try await helper.ensureBuilt(sdk: SDKIdentity(path: "/SDK/a.sdk", version: "27.3", build: "1"))
        #expect(a != b)
        #expect(runner.compileCalls.count == 2)
    }

    @Test func changedSourceRecompiles() async throws {
        let runner = FakeRunner()
        let dir = makeDir()
        let a = try await makeHelper(runner, dir: dir, source: "one").ensureBuilt(sdk: sdk)
        let b = try await makeHelper(runner, dir: dir, source: "two").ensureBuilt(sdk: sdk)
        #expect(a != b)
        #expect(runner.compileCalls.count == 2)
    }

    @Test func compileArgvIsExact() async throws {
        let runner = FakeRunner()
        _ = try await makeHelper(runner).ensureBuilt(sdk: sdk)
        let call = try #require(runner.compileCalls.first)
        #expect(call.executable == "/usr/bin/xcrun")
        #expect(call.timeout == .seconds(120))
        let args = call.args
        #expect(Array(args.prefix(9)) == ["--sdk", "iphonesimulator", "clang", "-arch", "arm64", "-arch", "x86_64",
                                          "-mios-simulator-version-min=15.0", "-isysroot"])
        #expect(args[9] == "/SDK/a.sdk")
        #expect(Array(args[10..<15]) == ["-fobjc-arc", "-Os", "-framework", "Foundation", "-o"])
        #expect(args.count == 17)
    }

    @Test func concurrentFirstCallsCompileOnce() async throws {
        let runner = FakeRunner()
        runner.compileDelay = .milliseconds(150)
        let helper = makeHelper(runner)
        let urls = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<6 { group.addTask { try await helper.ensureBuilt(sdk: sdk) } }
            return try await group.reduce(into: [URL]()) { $0.append($1) }
        }
        #expect(Set(urls).count == 1)
        #expect(runner.compileCalls.count == 1)
    }

    @Test func cacheDirectoryIs0700EvenWhenPreexisting() async throws {
        let dir = makeDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        _ = try await makeHelper(FakeRunner(), dir: dir).ensureBuilt(sdk: sdk)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int)
        #expect(mode == 0o700)
    }

    @Test func aCompileSweepsBuildLeftoversOlderThanTheCompileTimeout() async throws {
        let dir = makeDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stale = dir.appendingPathComponent(".build-OLD.m"), staleBin = dir.appendingPathComponent(".build-OLD.bin")
        let fresh = dir.appendingPathComponent(".build-NEW.m"), other = dir.appendingPathComponent("keep-me")
        for url in [stale, staleBin, fresh, other] { try Data("x".utf8).write(to: url) }
        let old = Date().addingTimeInterval(-(AXSettingsHelper.compileTimeout.seconds + 60))
        for url in [stale, staleBin, other] { try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }
        _ = try await makeHelper(FakeRunner(), dir: dir).ensureBuilt(sdk: sdk)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(!FileManager.default.fileExists(atPath: staleBin.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path), "a running compile's temp file is kept")
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func theLiveCacheDirectoryHonoursAnAbsoluteOverrideOnly() {
        let home = AXSettingsHelper.liveCacheDirectory([:])
        #expect(home.path.hasSuffix("Library/Caches/Percolator/sim-ax-settings"))
        #expect(AXSettingsHelper.liveCacheDirectory([AXSettingsHelper.cacheOverrideVariable: "/tmp/x"]).path == "/tmp/x")
        #expect(AXSettingsHelper.liveCacheDirectory([AXSettingsHelper.cacheOverrideVariable: "rel"]) == home)
    }

    @Test func compileFailureLeavesNoPartialAndFailsWithReason() async throws {
        let runner = FakeRunner()
        runner.compileStatus = 1
        runner.leaveBinaryOnFailure = true
        let dir = makeDir()
        let helper = makeHelper(runner, dir: dir)
        await #expect(throws: AXSettingsError.self) { try await helper.ensureBuilt(sdk: sdk) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func failedCompileIsNegativeCachedForAMinutePerSDKIdentity() async throws {
        let runner = FakeRunner()
        runner.compileStatus = 1
        let clock = TestClock()
        let helper = makeHelper(runner, clock: clock)
        await #expect(throws: AXSettingsError.self) { try await helper.ensureBuilt(sdk: sdk) }
        // Within the TTL: same error, no new compile.
        clock.advance(.seconds(59))
        await #expect(throws: AXSettingsError.self) { try await helper.ensureBuilt(sdk: sdk) }
        #expect(runner.compileCalls.count == 1)
        // A different SDK identity is a different key: it compiles.
        await #expect(throws: AXSettingsError.self) { try await helper.ensureBuilt(sdk: SDKIdentity(path: "/SDK/b.sdk", version: "27.3", build: "2")) }
        #expect(runner.compileCalls.count == 2)
        // After the TTL it tries again, and a fixed toolchain recovers.
        clock.advance(.seconds(2))
        runner.compileStatus = 0
        _ = try await helper.ensureBuilt(sdk: sdk)
        #expect(runner.compileCalls.count == 3)
        _ = try await helper.ensureBuilt(sdk: sdk)
        #expect(runner.compileCalls.count == 3)
    }

    // MARK: Cache trust

    private func helperFile(_ helper: AXSettingsHelper, dir: URL) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return helper.helperURL(for: sdk)
    }

    @Test func untrustedCacheEntriesAreRebuilt() async throws {
        let cases: [(String, (URL, URL) throws -> Void)] = [
            ("symlink", { url, dir in
                let target = dir.appendingPathComponent("target")
                try Data("bin".utf8).write(to: target)
                chmod(target.path, 0o755)
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
            }),
            ("group-writable", { url, _ in
                try Data("bin".utf8).write(to: url)
                chmod(url.path, 0o775)
            }),
            ("empty", { url, _ in
                try Data().write(to: url)
                chmod(url.path, 0o755)
            }),
            ("not-executable", { url, _ in
                try Data("bin".utf8).write(to: url)
                chmod(url.path, 0o644)
            }),
        ]
        for (name, plant) in cases {
            let runner = FakeRunner()
            let dir = makeDir()
            let helper = makeHelper(runner, dir: dir)
            let url = try helperFile(helper, dir: dir)
            try plant(url, dir)
            let built = try await helper.ensureBuilt(sdk: sdk)
            #expect(runner.compileCalls.count == 1, "\(name) must not be reused")
            var info = stat()
            #expect(lstat(built.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG, "\(name) replaced by a regular file")
        }
    }

    @Test func cacheHitReforcesDirectoryMode() async throws {
        let runner = FakeRunner()
        let dir = makeDir()
        let helper = makeHelper(runner, dir: dir)
        _ = try await helper.ensureBuilt(sdk: sdk)
        chmod(dir.path, 0o755)
        _ = try await helper.ensureBuilt(sdk: sdk)
        #expect(runner.compileCalls.count == 1)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int)
        #expect(mode == 0o700)
    }

    @Test func compileArgumentsArePartOfTheCacheKey() {
        // The key hashes source + SDK identity + the argument vector, so it differs from the old source+identity hash.
        let helper = makeHelper(FakeRunner())
        let old = SHA256.hash(data: Data(("src" + "\0" + sdk.identity).utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(helper.cacheKey(for: sdk) != old)
        #expect(helper.cacheKey(for: sdk) == makeHelper(FakeRunner()).cacheKey(for: sdk))
    }

    @Test func spawnArgvIsExactAndParsesResult() async throws {
        let runner = FakeRunner()
        let helper = makeHelper(runner)
        let result = try await helper.set(udid: udid, key: "reduceMotion", value: "on")
        #expect(result == ["reduceMotion": "on"])
        let call = try #require(runner.spawnCalls.first)
        let url = helper.helperURL(for: SDKIdentity(path: "/SDK/iPhoneSimulator.sdk", version: "27.2", build: "24B8118"))
        #expect(call.executable == "/usr/bin/xcrun")
        #expect(call.args == ["simctl", "spawn", udid, url.path, "set", "reduceMotion", "on"])
        #expect(call.timeout == .seconds(30))
    }

    @Test func getAndStatusArgv() async throws {
        let runner = FakeRunner()
        runner.spawnStdout = "reduceMotion=off\nvoiceOver=on\ncolorFilter=none\n"
        let helper = makeHelper(runner)
        _ = try await helper.get(udid: udid, key: "colorFilter")
        let status = try await helper.status(udid: udid)
        #expect(status == ["reduceMotion": "off", "voiceOver": "on", "colorFilter": "none"])
        #expect(runner.spawnCalls.map { Array($0.args.suffix(from: 4)) } == [["get", "colorFilter"], ["status"]])
    }

    @Test(arguments: [
        ("reduceMotion", "on; rm"), ("reduceMotion", "clear"), ("colorFilter", "on"), ("colorFilter", "-all"),
        ("voiceOver", ""), ("reduceTransparency", "ON"), ("bogus", "on"), ("reduceMotion\n", "on"),
    ])
    func hostileValuesNeverReachArgv(key: String, value: String) async throws {
        let runner = FakeRunner()
        let helper = makeHelper(runner)
        await #expect(throws: AXSettingsError.self) { try await helper.set(udid: udid, key: key, value: value) }
        #expect(runner.spawnCalls.isEmpty)
    }

    @Test func hostileUDIDNeverReachesArgv() async throws {
        let runner = FakeRunner()
        let helper = makeHelper(runner)
        for bad in ["", "--help", udid + "; rm", "not-a-uuid", "../x"] {
            await #expect(throws: AXSettingsError.self) { try await helper.status(udid: bad) }
        }
        #expect(runner.calls.isEmpty)
    }

    @Test func liquidGlassIsReportedUnsupportedWithoutSpawning() async throws {
        let runner = FakeRunner()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(makeHelper(runner))
        let reply = await table.handle(WorkerRequest(id: 1, op: "axSet", udid: udid, args: ["key": "liquidGlass", "value": "clear"]))
        #expect(!reply.ok)
        #expect(reply.message?.contains("not supported") == true)
        #expect(runner.spawnCalls.isEmpty)
    }

    @Test func spawnFailureIsOkFalseWithStderr() async throws {
        let runner = FakeRunner()
        runner.spawnStatus = 1
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(makeHelper(runner))
        let reply = await table.handle(WorkerRequest(id: 2, op: "axStatus", udid: udid))
        #expect(!reply.ok)
        #expect(reply.message?.contains("device not booted") == true)
    }

    @Test func setReadBackMismatchIsOkFalse() async throws {
        let runner = FakeRunner()
        runner.spawnStdout = "reduceMotion=off\n"
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(makeHelper(runner))
        let reply = await table.handle(WorkerRequest(id: 8, op: "axSet", udid: udid, args: ["key": "reduceMotion", "value": "on"]))
        #expect(!reply.ok)
        #expect(reply.message?.contains("setting did not apply") == true)
    }

    @Test func colorFilterSetComparesEffectiveValue() async throws {
        let runner = FakeRunner()
        runner.spawnStdout = "colorFilter=none\n"
        let helper = makeHelper(runner)
        await #expect(throws: AXSettingsError.self) { try await helper.set(udid: udid, key: "colorFilter", value: "protanopia") }
        runner.spawnStdout = "colorFilter=protanopia\n"
        let ok = try await helper.set(udid: udid, key: "colorFilter", value: "protanopia")
        #expect(ok == ["colorFilter": "protanopia"])
    }

    @Test(arguments: [
        (CommandError.timedOut("/usr/bin/xcrun"), "timed out"), (CommandError.launchFailed("no such file"), "launch failed"),
    ])
    func spawnRunnerErrorsMapToOkFalse(error: CommandError, text: String) async throws {
        let runner = FakeRunner()
        runner.spawnError = error
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(makeHelper(runner))
        let reply = await table.handle(WorkerRequest(id: 9, op: "axStatus", udid: udid))
        #expect(!reply.ok)
        #expect(reply.message?.contains("accessibility helper failed") == true)
        #expect(reply.message?.contains(text) == true)
    }

    @Test(arguments: [
        (CommandError.timedOut("/usr/bin/xcrun"), "timed out"), (CommandError.launchFailed("no such file"), "launch failed"),
    ])
    func compileRunnerErrorsMapToOkFalse(error: CommandError, text: String) async throws {
        let runner = FakeRunner()
        runner.compileError = error
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(makeHelper(runner))
        let reply = await table.handle(WorkerRequest(id: 10, op: "axStatus", udid: udid))
        #expect(!reply.ok)
        #expect(reply.message?.contains("helper compile failed") == true)
        #expect(reply.message?.contains(text) == true)
        #expect(runner.spawnCalls.isEmpty)
    }

    // MARK: SDK identity

    @Test func sdkIdentityFailsWhenOnlyTheVersionQueryFails() async throws {
        let runner = FakeRunner()
        runner.versionFails = true
        await #expect(throws: AXSettingsError.self) { try await SDKIdentity.resolve(runner: runner) }
        let error = await #expect(throws: AXSettingsError.self) { try await SDKIdentity.resolve(runner: runner) }
        #expect(error?.description.contains("--show-sdk-version") == true)
    }

    @Test func sdkIdentityRejectsRelativePath() async throws {
        let runner = FakeRunner()
        runner.sdkPath = "iPhoneSimulator.sdk"
        let error = await #expect(throws: AXSettingsError.self) { try await SDKIdentity.resolve(runner: runner) }
        #expect(error?.description.contains("not absolute") == true)
    }

    @Test func sdkIdentityResolvesOncePerHelper() async throws {
        let runner = FakeRunner()
        let helper = makeHelper(runner)
        _ = try await helper.resolveSDK()
        _ = try await helper.resolveSDK()
        #expect(runner.sdkPathQueries == 1)
    }

    // MARK: Ops and capability

    private func helloResult(_ table: WorkerOpTable) async -> [String: String] {
        await table.handle(WorkerRequest(id: 0, op: "hello")).result ?? [:]
    }

    @Test func opsAreRegisteredAndCapabilityReportedWhenSDKPresent() async throws {
        let runner = FakeRunner()
        let helper = makeHelper(runner)
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(helper)
        let hello = await helloResult(table)
        #expect(hello["capabilities"] == "axSettings")
        #expect(hello["reason.axSettings"] == nil)
        let set = await table.handle(WorkerRequest(id: 3, op: "axSet", udid: udid, args: ["key": "reduceMotion", "value": "on"]))
        #expect(set == .success(3, ["reduceMotion": "on"]))
        let get = await table.handle(WorkerRequest(id: 4, op: "axGet", udid: udid, args: ["key": "reduceMotion"]))
        #expect(get.ok)
        let status = await table.handle(WorkerRequest(id: 5, op: "axStatus", udid: udid))
        #expect(status.ok)
        await helper.settleBackground()
        #expect(runner.compileCalls.count == 1)
    }

    /// A caller that found no helper yet, then reached the lock only after another caller's compile finished, uses that
    /// helper instead of compiling again (`hello`'s background compile behind an `axSet`'s under load, #472).
    @Test func aCallerReachingTheLockAfterAnotherBuildFinishedDoesNotCompileAgain() async throws {
        let runner = FakeRunner()
        let helper = makeHelper(runner)
        let (reached, arrived) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let callers = Mutex(0)
        helper.beforeBuildLock = {
            guard callers.withLock({ $0 += 1; return $0 }) == 1 else { return }
            arrived.yield()
            for await _ in released { break }
        }
        async let late = helper.ensureBuilt(sdk: sdk)
        for await _ in reached { break }
        let built = try await helper.ensureBuilt(sdk: sdk)
        #expect(runner.compileCalls.count == 1)
        release.yield()
        #expect(try await late == built)
        #expect(runner.compileCalls.count == 1)
    }

    @Test func capabilityAbsentWithReasonWhenSDKMissing() async throws {
        let runner = FakeRunner()
        runner.sdkFails = true
        let helper = makeHelper(runner)
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(helper)
        let hello = await helloResult(table)
        #expect(hello["capabilities"] == "")
        #expect(hello["reason.axSettings"]?.contains("SDK unavailable") == true)
        let reply = await table.handle(WorkerRequest(id: 6, op: "axSet", udid: udid, args: ["key": "reduceMotion", "value": "on"]))
        #expect(!reply.ok)
        #expect(reply.message?.contains("SDK unavailable") == true)
        await helper.settleBackground()
        #expect(runner.compileCalls.isEmpty)
    }

    @Test func sdkResolutionFailureIsRetriedAtTheNextHello() async throws {
        let runner = FakeRunner()
        runner.sdkFails = true
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(makeHelper(runner))
        #expect(await helloResult(table)["capabilities"] == "")
        runner.sdkFails = false
        #expect(await helloResult(table)["capabilities"] == "axSettings")
    }

    @Test func helloStartsABackgroundCompileWithoutWaitingForIt() async throws {
        let runner = FakeRunner()
        runner.compileDelay = .milliseconds(400)
        let helper = makeHelper(runner)
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(helper)
        #expect(await helloResult(table)["capabilities"] == "axSettings")
        #expect(runner.compilesFinished == 0, "hello must not wait for the compile")
        _ = await helloResult(table)
        await helper.settleBackground()
        #expect(runner.compileCalls.count == 1, "a second hello shares the compile / cache")
        #expect(runner.compilesFinished == 1)
    }

    @Test func failedBackgroundCompileDropsTheCapabilityWithReasonAtTheNextHello() async throws {
        let runner = FakeRunner()
        runner.compileStatus = 1
        let helper = makeHelper(runner)
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(helper)
        #expect(await helloResult(table)["capabilities"] == "axSettings")
        await helper.settleBackground()
        let second = await helloResult(table)
        #expect(second["capabilities"] == "")
        #expect(second["reason.axSettings"]?.contains("compile failed") == true)
        #expect(second["reason.axSettings"]?.contains("boom") == true)
        #expect(runner.compileCalls.count == 1, "negative cache: hello does not retry within the TTL")
    }

    @Test func compileFailureRepliesOkFalseAndDropsCapability() async throws {
        let runner = FakeRunner()
        runner.compileStatus = 1
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAXSettings(makeHelper(runner))
        let reply = await table.handle(WorkerRequest(id: 7, op: "axSet", udid: udid, args: ["key": "voiceOver", "value": "on"]))
        #expect(!reply.ok)
        #expect(reply.message?.contains("compile failed") == true)
        #expect(reply.message?.contains("boom") == true)
        let hello = await helloResult(table)
        #expect(hello["capabilities"] == "")
        #expect(hello["reason.axSettings"]?.contains("boom") == true)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ProcessCommandRunnerTests {
    @Test func runsWithOnlyDeveloperDirInEnvironment() async throws {
        let runner = ProcessCommandRunner(developerDir: { "/dev/dir" })
        let result = try await runner.run("/usr/bin/env", [], timeout: .seconds(10))
        #expect(result.status == 0)
        #expect(result.stdout == "DEVELOPER_DIR=/dev/dir\n")
    }

    @Test func nonZeroStatusAndStderrAreReturned() async throws {
        let runner = ProcessCommandRunner(developerDir: { "" })
        let result = try await runner.run("/bin/sh", ["-c", "echo oops >&2; exit 3"], timeout: .seconds(10))
        #expect(result.status == 3)
        #expect(result.stderr == "oops\n")
    }

    @Test func missingExecutableIsLaunchFailure() async throws {
        let runner = ProcessCommandRunner(developerDir: { "" })
        await #expect(throws: CommandError.self) { try await runner.run("/nonexistent/x", [], timeout: .seconds(1)) }
    }

    @Test func deadlineKillsTheChild() async throws {
        let runner = ProcessCommandRunner(developerDir: { "" })
        let start = ContinuousClock.now
        await #expect(throws: CommandError.timedOut("/bin/sleep")) { try await runner.run("/bin/sleep", ["30"], timeout: .milliseconds(300)) }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func termIgnoringChildIsKilledAfterGrace() async throws {
        let runner = ProcessCommandRunner(developerDir: { "" }, killGrace: .milliseconds(200))
        let start = ContinuousClock.now
        await #expect(throws: CommandError.self) {
            try await runner.run("/bin/sh", ["-c", "trap '' TERM; while :; do sleep 1; done"], timeout: .milliseconds(300))
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func cancellationKillsTheChild() async throws {
        let runner = ProcessCommandRunner(developerDir: { "" })
        let task = Task { try await runner.run("/bin/sleep", ["30"], timeout: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(200))
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CommandError.cancelled) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    // MARK: Process groups, pipes

    private func waitUntilGone(_ pid: pid_t, within seconds: Double = 5) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if kill(pid, 0) != 0 && errno == ESRCH { return true }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
        }
        return false
    }

    private func pidFromFile(_ path: String) async throws -> pid_t {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let text = try? String(contentsOfFile: path, encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return pid }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw AXSettingsError("pidfile never written")
    }

    @Test(arguments: [
        "sleep 30 & echo $! > \"$PIDFILE\"; wait",
        "trap '' TERM; sleep 30 & echo $! > \"$PIDFILE\"; wait",
    ])
    func deadlineKillsTheWholeProcessGroup(script: String) async throws {
        let pidfile = FileManager.default.temporaryDirectory.appendingPathComponent("pg-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: pidfile) }
        let runner = ProcessCommandRunner(developerDir: { "" }, killGrace: .milliseconds(300))
        let body = script.replacingOccurrences(of: "$PIDFILE", with: pidfile)
        await #expect(throws: CommandError.timedOut("/bin/sh")) {
            try await runner.run("/bin/sh", ["-c", body], timeout: .seconds(1))
        }
        let grandchild = try await pidFromFile(pidfile)
        let gone = await waitUntilGone(grandchild)
        if !gone { kill(grandchild, SIGKILL) }
        #expect(gone, "grandchild must die with its process group")
    }

    @Test func cancellationKillsTheWholeProcessGroup() async throws {
        let pidfile = FileManager.default.temporaryDirectory.appendingPathComponent("pgc-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: pidfile) }
        let runner = ProcessCommandRunner(developerDir: { "" }, killGrace: .milliseconds(300))
        let task = Task { try await runner.run("/bin/sh", ["-c", "sleep 30 & echo $! > \(pidfile); wait"], timeout: .seconds(60)) }
        let grandchild = try await pidFromFile(pidfile)
        task.cancel()
        await #expect(throws: CommandError.cancelled) { try await task.value }
        let gone = await waitUntilGone(grandchild)
        if !gone { kill(grandchild, SIGKILL) }
        #expect(gone)
    }

    @Test func childRunsInItsOwnProcessGroup() async throws {
        let runner = ProcessCommandRunner(developerDir: { "" })
        let result = try await runner.run("/bin/sh", ["-c", "ps -o pgid= -p $$; ps -o pid= -p $$"], timeout: .seconds(10))
        let numbers = result.stdout.split(whereSeparator: \.isNewline).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        #expect(numbers.count == 2 && numbers[0] == numbers[1], "the child leads its own group")
        #expect(numbers.first != Int(getpgrp()))
    }

    @Test func outputOverTheCapIsTruncatedWithoutDeadlock() async throws {
        let runner = ProcessCommandRunner(developerDir: { "" })
        let result = try await runner.run("/bin/sh", ["-c", "head -c 3000000 /dev/zero | tr '\\0' a"], timeout: .seconds(30))
        #expect(result.status == 0)
        #expect(result.stdout.utf8.count == ProcessCommandRunner.outputCap)
    }

    @Test func largeStdoutAndStderrTogetherDoNotDeadlock() async throws {
        let runner = ProcessCommandRunner(developerDir: { "" })
        let script = "head -c 200000 /dev/zero | tr '\\0' o & head -c 200000 /dev/zero | tr '\\0' e >&2 & wait"
        let result = try await runner.run("/bin/sh", ["-c", script], timeout: .seconds(30))
        #expect(result.status == 0)
        #expect(result.stdout.utf8.count == 200_000)
        #expect(result.stderr.utf8.count == 200_000)
    }

    @Test func daemonizedGrandchildHoldingThePipeDoesNotHangTheCall() async throws {
        let pidfile = FileManager.default.temporaryDirectory.appendingPathComponent("pgd-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: pidfile) }
        let runner = ProcessCommandRunner(developerDir: { "" })
        let start = ContinuousClock.now
        let result = try await runner.run("/bin/sh", ["-c", "sleep 30 & echo $! > \(pidfile); echo done"], timeout: .seconds(20))
        let elapsed = ContinuousClock.now - start
        if let text = try? String(contentsOfFile: pidfile, encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            kill(pid, SIGKILL)
        }
        #expect(result.status == 0)
        #expect(result.stdout == "done\n")
        #expect(elapsed < .seconds(10))
    }

    @Test func lateDeadlineDoesNotTurnASuccessIntoATimeout() {
        let control = ChildControl(grace: .milliseconds(10))
        _ = control.markExited()
        control.expire()
        control.cancel()
        let state = control.markExited()
        #expect(!state.stopped && !state.cancelled)
    }

    private final class Signals: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [Int32] = []
        func record(_ signal: Int32) { lock.withLock { sent.append(signal) } }
        var all: [Int32] { lock.withLock { sent } }
    }

    @Test func theDelayedKillNeverFiresAfterTheChildExited() async throws {
        let signals = Signals()
        let control = ChildControl(grace: .milliseconds(50), send: { _, signal in signals.record(signal) })
        control.attach(pid: 4242)
        control.expire()
        #expect(signals.all == [SIGTERM])
        _ = control.markExited() // exited, not yet reaped: stragglers are killed now, while the group id is still ours
        #expect(signals.all == [SIGTERM, SIGKILL])
        try await Task.sleep(for: .milliseconds(250))
        #expect(signals.all == [SIGTERM, SIGKILL], "no group signal once the leader may be reaped")
    }

    @Test func theDelayedKillFiresWhileTheChildIsAlive() async throws {
        let signals = Signals()
        let control = ChildControl(grace: .milliseconds(50), send: { _, signal in signals.record(signal) })
        control.attach(pid: 4242)
        control.expire()
        try await Task.sleep(for: .milliseconds(250))
        #expect(signals.all == [SIGTERM, SIGKILL])
        _ = control.markExited()
        #expect(signals.all == [SIGTERM, SIGKILL, SIGKILL])
    }

    @Test func anExitedChildIsNeverSignalled() {
        let signals = Signals()
        let control = ChildControl(grace: .milliseconds(10), send: { _, signal in signals.record(signal) })
        control.attach(pid: 4242)
        _ = control.markExited()
        control.kill()
        control.expire()
        #expect(signals.all.isEmpty)
    }

    @Test func killAllStopsEveryLiveChildOfTheRegistry() async throws {
        let registry = ChildRegistry()
        let runner = ProcessCommandRunner(developerDir: { "" }, children: registry)
        let task = Task { try await runner.run("/bin/sleep", ["30"], timeout: .seconds(60)) }
        let deadline = ContinuousClock.now + .seconds(5)
        while registry.count == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(registry.count == 1)
        let start = ContinuousClock.now
        registry.killAll()
        let result = try await task.value
        #expect(result.status == SIGKILL)
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(registry.count == 0)
    }

    @Test func childDoesNotInheritTheCallersFileDescriptors() async throws {
        let runner = ProcessCommandRunner(developerDir: { "" })
        let script = "for i in 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do if [ -e /dev/fd/$i ]; then echo open$i; fi; done"
        let result = try await runner.run("/bin/sh", ["-c", script], timeout: .seconds(10))
        #expect(result.stdout.isEmpty, "inherited fds: \(result.stdout)")
    }
}
