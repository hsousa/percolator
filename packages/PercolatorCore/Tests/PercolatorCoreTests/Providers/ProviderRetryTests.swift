import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A login shell whose captures fail (`failures` times, answering a PATH without claude) before landing `landed`; `known()`
/// mirrors `ShellEnvironment.known()`: the last result with its failure, `stale` deciding `isCurrent`.
private actor FlakyShell {
    private var failures: Int
    private let landed: [String: String]
    private var last: KnownEnvironment?
    private(set) var captures = 0
    var stale = false

    init(failures: Int, landed: [String: String]) {
        self.failures = failures
        self.landed = landed
    }

    func full() -> [String: String] {
        captures += 1
        if failures > 0 {
            failures -= 1
            last = KnownEnvironment(environment: ["PATH": "/nonexistent-bin"], isCurrent: true, failure: .timedOut)
        } else {
            last = KnownEnvironment(environment: landed, isCurrent: true)
        }
        return last?.environment ?? [:]
    }

    func known() -> KnownEnvironment {
        var known = last ?? KnownEnvironment(environment: ["PATH": "/nonexistent-bin"], isCurrent: false)
        if stale { known.isCurrent = false }
        return known
    }

    func setStale(_ value: Bool) { stale = value }
}

/// A PATH the test switches by hand: the known environment is always current.
private actor SwitchablePath {
    var path = "/nonexistent-bin"
    func set(_ value: String) { path = value }
}

/// A failed login-shell capture is retried on the supervisor's clock (30 s, doubling to 5 min) and the providers are
/// republished when it succeeds, with no hello; providers are also re-checked every 5 min (#455).
@Suite(.timeLimit(.minutes(1))) struct ProviderRetryTests {
    private static func agents(_ f: ManagerFixture, clock: ManualClock, shell: FlakyShell) -> AgentSupervisor {
        AgentSupervisor(
            store: f.store, accounts: f.accounts,
            configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { await shell.full() }, clock: clock, knownEnvironment: { await shell.known() })
    }

    private static func waitForCaptures(_ shell: FlakyShell, _ count: Int) async throws {
        for _ in 0 ..< 400 where await shell.captures < count { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedCaptureIsRetriedAndTheRetryRepublishesWithoutAHello() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let stubPath = try StubClaude.path(in: f.temp.url)
        let clock = ManualClock()
        let shell = FlakyShell(failures: 1, landed: ["PATH": stubPath])
        let agents = Self.agents(f, clock: clock, shell: shell)
        var events = f.hub.subscribe().makeAsyncIterator()

        await agents.refreshProviders()
        await clock.waitForSleepers(1)
        #expect(await shell.captures == 1)
        #expect(await f.store.providers.first?.available == false)

        clock.advance(by: .seconds(30))
        var sawAvailable = false
        while let event = await events.next()?.event {
            if case let .providersUpdated(infos) = event, infos.first?.available == true { sawAvailable = true; break }
        }
        #expect(sawAvailable)
        #expect(await shell.captures == 2)
        // Landed: no further retry is scheduled.
        try await Task.sleep(for: .milliseconds(20))
        #expect(clock.sleeperCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func retriesBackOffAndAHelloMeanwhileStartsNoExtraCapture() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let clock = ManualClock()
        let shell = FlakyShell(failures: 3, landed: ["PATH": "/usr/bin"])
        let agents = Self.agents(f, clock: clock, shell: shell)

        await agents.refreshProviders()
        await clock.waitForSleepers(1)
        // A hello while the retry waits, the failed capture gone stale: still one capture.
        await shell.setStale(true)
        await agents.refreshProviders()
        #expect(await shell.captures == 1)

        clock.advance(by: .seconds(29))
        try await Task.sleep(for: .milliseconds(20))
        #expect(await shell.captures == 1)
        clock.advance(by: .seconds(1))
        try await Self.waitForCaptures(shell, 2)
        #expect(await shell.captures == 2)

        // The second wait is 60 s.
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(59))
        try await Task.sleep(for: .milliseconds(20))
        #expect(await shell.captures == 2)
        clock.advance(by: .seconds(1))
        try await Self.waitForCaptures(shell, 3)
        #expect(await shell.captures == 3)
    }

    @Test func theRetryDelayDoublesUpToFiveMinutes() {
        let delays = (0 ..< 7).map { AgentSupervisor.captureRetryDelay(attempt: $0) }
        #expect(delays == [.seconds(30), .seconds(60), .seconds(120), .seconds(240), .seconds(300), .seconds(300), .seconds(300)])
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownCancelsAPendingRetry() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let clock = ManualClock()
        let shell = FlakyShell(failures: 5, landed: ["PATH": "/usr/bin"])
        let agents = Self.agents(f, clock: clock, shell: shell)

        await agents.refreshProviders()
        await clock.waitForSleepers(1)
        await agents.shutdown()
        for _ in 0 ..< 400 where clock.sleeperCount > 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .seconds(600))
        try await Task.sleep(for: .milliseconds(20))
        #expect(await shell.captures == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func providersAreRecheckedPeriodically() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let stubPath = try StubClaude.path(in: f.temp.url)
        let clock = ManualClock()
        let path = SwitchablePath()
        let agents = AgentSupervisor(
            store: f.store, accounts: f.accounts,
            configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": await path.path] }, clock: clock)
        await agents.refreshProviders()
        #expect(await f.store.providers.first?.available == false)

        await agents.startProviderRechecks()
        await clock.waitForSleepers(1)
        await path.set(stubPath)
        var events = f.hub.subscribe().makeAsyncIterator()
        clock.advance(by: .seconds(300))
        var sawAvailable = false
        while let event = await events.next()?.event {
            if case let .providersUpdated(infos) = event, infos.first?.available == true { sawAvailable = true; break }
        }
        #expect(sawAvailable)
        // It keeps checking: the next interval sees claude gone again.
        await path.set("/nonexistent-bin")
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(300))
        var sawUnavailable = false
        while let event = await events.next()?.event {
            if case let .providersUpdated(infos) = event, infos.first?.available == false { sawUnavailable = true; break }
        }
        #expect(sawUnavailable)
        await agents.shutdown()
    }
}
