import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A login shell whose next `failures` captures fail with `failure` (answering a PATH without claude) before landing
/// `landed`; `known()` mirrors `ShellEnvironment.known()`. `invalidations` counts `providers.check`'s forced recaptures.
/// `holdNextCapture()` parks the next capture until `release()`; `waitForCaptures(_:)` returns once that many started.
private actor ScriptedShell {
    private var failures: Int
    private let failure: ShellEnvironment.CaptureFailure
    private let landed: [String: String]
    private var last: KnownEnvironment?
    private(set) var captures = 0
    private(set) var invalidations = 0
    private var holding = false
    private var held: CheckedContinuation<Void, Never>?
    private var countWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func holdNextCapture() { holding = true }

    /// What `known()` answers until the next capture lands.
    func seed(_ known: KnownEnvironment) { last = known }

    func release() {
        held?.resume()
        held = nil
    }

    /// Returns once `count` captures started, or once the caller is cancelled (its time limit): a cancelled wait that
    /// never returned kept a whole Core run from ending (#496).
    func waitForCaptures(_ count: Int) async {
        guard captures < count else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { countWaiters.append((count, $0)) }
        } onCancel: {
            Task { await self.resumeAll() }
        }
    }

    /// Ends every wait (cancellation): the waiters and a held capture.
    private func resumeAll() {
        countWaiters.forEach { $0.1.resume() }
        countWaiters = []
        release()
    }

    init(failures: Int, failure: ShellEnvironment.CaptureFailure = .timedOut, landed: [String: String]) {
        self.failures = failures
        self.failure = failure
        self.landed = landed
    }

    func full() async -> [String: String] {
        captures += 1
        let ready = countWaiters.filter { $0.0 <= captures }
        countWaiters.removeAll { $0.0 <= captures }
        for (_, waiter) in ready { waiter.resume() }
        if holding {
            holding = false
            await withTaskCancellationHandler {
                await withCheckedContinuation { held = $0 }
            } onCancel: {
                Task { await self.resumeAll() }
            }
        }
        if failures > 0 {
            failures -= 1
            last = KnownEnvironment(environment: ["PATH": "/nonexistent-bin"], isCurrent: true, failure: failure)
        } else {
            last = KnownEnvironment(environment: landed, isCurrent: true)
        }
        return last?.environment ?? [:]
    }

    func known() -> KnownEnvironment {
        last ?? KnownEnvironment(environment: ["PATH": "/nonexistent-bin"], isCurrent: false)
    }

    func invalidate() { invalidations += 1 }
}

/// `providers.check` (#457): captures the login shell now (waking a #455 retry wait), re-probes and answers the list;
/// `ProviderInfo.unavailableKind` says why a provider can't run.
@Suite(.timeLimit(.minutes(1))) struct ProviderCheckTests {
    private static func agents(_ f: ManagerFixture, clock: ManualClock, shell: ScriptedShell) -> AgentSupervisor {
        AgentSupervisor(
            store: f.store, accounts: f.accounts,
            configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { await shell.full() }, clock: clock, knownEnvironment: { await shell.known() },
            invalidateEnvironment: { await shell.invalidate() })
    }

    @Test(.timeLimit(.minutes(1)))
    func checkCapturesNowDuringARetryWaitAndEndsTheRetries() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let stubPath = try StubClaude.path(in: f.temp.url)
        let clock = ManualClock()
        let shell = ScriptedShell(failures: 1, landed: ["PATH": stubPath])
        let agents = Self.agents(f, clock: clock, shell: shell)

        await agents.refreshProviders()
        await clock.waitForSleepers(1)
        #expect(await shell.captures == 1)

        let infos = await agents.checkProviders()
        #expect(await shell.invalidations == 1)
        #expect(await shell.captures == 2)
        #expect(infos.first { $0.id == .claude }?.available == true)
        #expect(await f.store.providers.first { $0.id == .claude }?.available == true)
        // The capture landed: the retry wait was ended and no new one is scheduled.
        #expect(await !agents.hasEnvironmentCaptureForTesting)
    }

    /// A hello's refresh while the check's capture runs reads the stale environment: it must not overwrite the check.
    @Test(.timeLimit(.minutes(1)))
    func aRefreshDuringTheCheckDoesNotWinOverIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let stubPath = try StubClaude.path(in: f.temp.url)
        let clock = ManualClock()
        let shell = ScriptedShell(failures: 0, landed: ["PATH": stubPath])
        let agents = Self.agents(f, clock: clock, shell: shell)
        // Current (no background capture of its own) but without claude: what a hello reads while the check captures.
        await shell.seed(KnownEnvironment(environment: ["PATH": "/nonexistent-bin"], isCurrent: true))
        await shell.holdNextCapture()

        async let checked = agents.checkProviders()
        await shell.waitForCaptures(1)
        // The known environment is the stale fallback: this refresh publishes Claude unavailable.
        await agents.refreshProviders()
        #expect(await f.store.providers.first { $0.id == .claude }?.available == false)
        await shell.release()
        let infos = await checked
        #expect(infos.first { $0.id == .claude }?.available == true)
        #expect(await f.store.providers.first { $0.id == .claude }?.available == true)
        await agents.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCheckThatFailsAgainKeepsRetrying() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let clock = ManualClock()
        let shell = ScriptedShell(failures: 5, landed: ["PATH": "/usr/bin"])
        let agents = Self.agents(f, clock: clock, shell: shell)

        let infos = await agents.checkProviders()
        #expect(await shell.captures == 1)
        let claude = try #require(infos.first { $0.id == .claude })
        #expect(claude.available == false)
        #expect(claude.unavailableKind == .captureTimedOut)
        // Still failing: the retry loop runs again (from its first, 30 s delay).
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(30))
        await shell.waitForCaptures(2)
        #expect(await shell.captures == 2)
        await agents.shutdown()
    }

    @Test(arguments: [
        (ShellEnvironment.CaptureFailure.timedOut, ProviderUnavailableKind.captureTimedOut),
        (.noMarker, .captureFailed), (.launch("x"), .captureFailed), (.exited(.exited(1)), .captureFailed), (.undecodable, .captureFailed),
    ])
    func aFailedCaptureNamesItsKind(failure: ShellEnvironment.CaptureFailure, kind: ProviderUnavailableKind) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let clock = ManualClock()
        let shell = ScriptedShell(failures: 1, failure: failure, landed: ["PATH": "/usr/bin"])
        let agents = Self.agents(f, clock: clock, shell: shell)
        _ = await shell.full()

        await agents.refreshProviders()
        let claude = try #require(await f.store.providers.first { $0.id == .claude })
        #expect(claude.unavailableKind == kind)
        #expect(claude.unavailableReason == ProviderSearchPath.unavailableReason(failure, displayName: "Claude"))
        await agents.shutdown()
    }

    /// What a create checks (`providerInfo(_:project:)`, its `providerUnavailable` message) names a failed capture too
    /// (#1116), never "set claude.binaryPath".
    @Test(.timeLimit(.minutes(1)))
    func aCreateOnAFailedCaptureSaysTheShellFailed() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let shell = ScriptedShell(failures: 1, landed: ["PATH": "/usr/bin"])
        let agents = Self.agents(f, clock: ManualClock(), shell: shell)
        let info = await agents.providerInfo(.claude, project: nil)
        #expect(info.unavailableKind == .captureTimedOut)
        let reason = try #require(info.unavailableReason)
        #expect(reason == ProviderSearchPath.unavailableReason(.timedOut, displayName: "Claude"))
        #expect(reason.contains("login shell"))
        #expect(!reason.contains("binaryPath"))
        await agents.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingBinaryOnACapturedPathIsNotFoundWithTheSearchedPath() async throws {
        let f = try await ManagerFixture.make(environment: { ["PATH": "/nonexistent-a:\(NSHomeDirectory())/nonexistent-b:/nonexistent-a"] })
        defer { f.temp.remove() }
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        await f.agents.refreshProviders()
        let claude = try #require(await f.store.providers.first { $0.id == .claude })
        #expect(claude.available == false)
        #expect(claude.unavailableKind == .notFound)
        #expect(claude.searchedPath == ["/nonexistent-a", "~/nonexistent-b"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aConfiguredPathThatIsMissingIsNotFoundWithoutASearch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try #"{"claude":{"binaryPath":"/nonexistent/claude"}}"#.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        await f.agents.refreshProviders()
        let claude = try #require(await f.store.providers.first { $0.id == .claude })
        #expect(claude.unavailableKind == .notFound)
        #expect(claude.searchedPath == nil)
    }

    /// A directory (e.g. one pasted from the searched list) is no binary, configured or found on PATH.
    @Test(.timeLimit(.minutes(1)))
    func aDirectoryIsNeverTheBinary() async throws {
        let bin = FileManager.default.temporaryDirectory.appending(path: "dir-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin.appending(path: "claude", directoryHint: .isDirectory), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        let f = try await ManagerFixture.make(environment: { ["PATH": bin.path] })
        defer { f.temp.remove() }
        try #"{"claude":{"binaryPath":"\#(bin.path)"}}"#.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        await f.agents.refreshProviders()
        #expect(await f.store.providers.first { $0.id == .claude }?.available == false)
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        await f.agents.refreshProviders()
        #expect(await f.store.providers.first { $0.id == .claude }?.available == false)
        #expect(ProviderSearchPath.isRunnableFile(f.fake.executable.path))
    }

    /// A configured path that doesn't resolve stays `notFound` even on a failed capture's fallback: PATH played no part.
    @Test func aConfiguredPathMissIsNeverACaptureFailure() {
        let configured = ProviderInfo(
            id: .claude, displayName: "Claude", available: false, unavailableReason: "set it", unavailableKind: .notFound)
        #expect(ProviderSearchPath.naming(.timedOut, in: configured).unavailableKind == .notFound)
        #expect(ProviderSearchPath.naming(.timedOut, in: configured).unavailableReason == "set it")
        var searched = configured
        searched.searchedPath = ["/usr/bin"]
        #expect(ProviderSearchPath.naming(.timedOut, in: searched).unavailableKind == .captureTimedOut)
        #expect(ProviderSearchPath.naming(.timedOut, in: searched).unavailableReason == ProviderSearchPath.unavailableReason(.timedOut, displayName: "Claude"))
        #expect(ProviderSearchPath.naming(.cancelled, in: searched).unavailableKind == .notFound)
        #expect(ProviderSearchPath.naming(.cancelled, in: searched).unavailableReason == "set it")
        #expect(ProviderSearchPath.naming(nil, in: searched).unavailableKind == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAvailableProviderHasNoKind() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await f.agents.refreshProviders()
        let claude = try #require(await f.store.providers.first { $0.id == .claude })
        #expect(claude.available)
        #expect(claude.unavailableKind == nil && claude.searchedPath == nil)
    }

    /// Setting a binary path in Settings > Agents re-checks the providers at once.
    @Test(.timeLimit(.minutes(1)))
    func settingABinaryPathRechecksTheProviders() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        await f.agents.refreshProviders()
        #expect(await f.store.providers.first { $0.id == .claude }?.available == false)
        let service = HostSettingsService(
            configFile: f.paths.configFile, loader: ConfigLoader(paths: f.paths), setPoolBudget: { _, _ in }, knownPools: { [] },
            probes: HostSettingsService.Probes(appleModelAvailable: { false }, userShimsInstalled: { false }), publish: { _ in })
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            hostSettings: service)
        let set = Request.hostSetSetting(HostSettingParams(key: HostSettingKey.binaryPath(.claude), value: .string(f.fake.executable.path)))
        #expect(await handler.handle(set) == .accepted)
        #expect(await f.store.providers.first { $0.id == .claude }?.available == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func theRequestHandlerAnswersTheList() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case let .providers(infos) = await handler.handle(.providersCheck) else {
            Issue.record("expected providers"); return
        }
        #expect(infos.map(\.id) == AgentProviders.default.ids)
    }
}

/// `ProviderSearchPath.summary`: the searched directories as shown to the person.
@Suite(.timeLimit(.minutes(1))) struct ProviderSearchPathTests {
    @Test func abbreviatesHomeDropsDuplicatesEmptiesAndShims() {
        let path = "/opt/bin::/h/me/bin:/opt/bin:/h/me/.percolator/xcslot/shims:/x/xcslot/shims/:/h/me:/h/meow"
        #expect(ProviderSearchPath.summary(path: path, home: "/h/me") == ["/opt/bin", "~/bin", "~", "/h/meow"])
    }

    @Test func nilOrEmptyPathIsEmpty() {
        #expect(ProviderSearchPath.summary(path: nil, home: "/h").isEmpty)
        #expect(ProviderSearchPath.summary(path: "", home: "/h").isEmpty)
    }

    @Test func homeWithATrailingSlashStillAbbreviates() {
        #expect(ProviderSearchPath.summary(path: "/h/me/bin", home: "/h/me/") == ["~/bin"])
    }
}
