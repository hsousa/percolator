import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A login-shell environment the test lands by hand: until then `full()` waits and `known()` is a PATH without claude,
/// not current (what `ShellEnvironment.known()` answers before its first capture).
private actor GatedEnvironment {
    private var landed: [String: String]?
    private var waiters: [CheckedContinuation<[String: String], Never>] = []
    private(set) var captures = 0

    func full() async -> [String: String] {
        captures += 1
        if let landed { return landed }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func known() -> KnownEnvironment {
        if let landed { return KnownEnvironment(environment: landed, isCurrent: true) }
        return KnownEnvironment(environment: ["PATH": "/nonexistent-bin"], isCurrent: false)
    }

    func land(_ environment: [String: String]) {
        landed = environment
        for waiter in waiters { waiter.resume(returning: environment) }
        waiters.removeAll()
    }
}

/// Known environments handed out in call order; the first waits for `release()`.
private actor ScriptedKnown {
    private let first: KnownEnvironment
    private let later: KnownEnvironment
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var calls = 0

    init(first: KnownEnvironment, later: KnownEnvironment) {
        self.first = first
        self.later = later
    }

    func next() async -> KnownEnvironment {
        calls += 1
        guard calls == 1 else { return later }
        if !released { await withCheckedContinuation { gate = $0 } }
        return first
    }

    func release() {
        released = true
        gate?.resume()
        gate = nil
    }
}

/// `refreshProviders` (a hello, startup) never waits on a login-shell capture, publishes what a background capture
/// changes, and never lets an older computation overwrite a newer one (#220).
@Suite(.timeLimit(.minutes(1))) struct ProviderRefreshTests {
    /// Global config without `claude.binaryPath`, so claude is found on the environment's PATH only.
    private static func pathOnlyConfig(_ f: ManagerFixture) throws {
        try "{}".write(to: f.paths.configFile, atomically: true, encoding: .utf8)
    }

    @Test(.timeLimit(.minutes(1)))
    func aHelloNeverWaitsOnTheCaptureAndTheCaptureIsPublishedOnceItLands() async throws {
        let gate = GatedEnvironment()
        let f = try await ManagerFixture.make(
            environment: { await gate.full() }, knownEnvironment: { await gate.known() })
        defer { f.temp.remove() }
        try Self.pathOnlyConfig(f)
        let stubPath = try StubClaude.path(in: f.temp.url)
        var events = f.hub.subscribe().makeAsyncIterator()
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)

        let start = ContinuousClock.now
        guard case let .welcome(welcome) = await handler.handle(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("expected welcome")
            return
        }
        #expect(ContinuousClock.now - start < TestTiming.prompt)
        #expect(welcome.snapshot.providers.first?.available == false)
        // The capture runs behind the hello.
        _ = await waitFor { await gate.captures > 0 }
        #expect(await gate.captures == 1)

        await gate.land(["PATH": stubPath])
        var sawAvailable = false
        while let event = await events.next()?.event {
            if case let .providersUpdated(infos) = event, infos.first?.available == true { sawAvailable = true; break }
        }
        #expect(sawAvailable)
        #expect(await f.store.providers.first?.available == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCurrentKnownEnvironmentStartsNoCapture() async throws {
        let gate = GatedEnvironment()
        let f = try await ManagerFixture.make(
            environment: { await gate.full() }, knownEnvironment: { KnownEnvironment(environment: ["PATH": "/usr/bin"], isCurrent: true) })
        defer { f.temp.remove() }
        await f.agents.refreshProviders()
        await f.agents.refreshProviders(publish: false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await gate.captures == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func anOlderRefreshNeverOverwritesANewerOne() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.pathOnlyConfig(f)
        let stubPath = try StubClaude.path(in: f.temp.url)
        let known = ScriptedKnown(
            first: KnownEnvironment(environment: ["PATH": "/nonexistent-bin"], isCurrent: true),
            later: KnownEnvironment(environment: ["PATH": stubPath], isCurrent: true))
        let agents = AgentSupervisor(
            store: f.store, accounts: f.accounts,
            configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": stubPath] }, knownEnvironment: { await known.next() })

        // The first refresh reads an environment without claude, but only after the second, which has it, is applied.
        let older = Task { await agents.refreshProviders() }
        _ = await waitFor { await known.calls > 0 }
        await agents.refreshProviders()
        #expect(await f.store.providers.first?.available == true)
        await known.release()
        await older.value
        #expect(await f.store.providers.first?.available == true)
    }

    /// #668: the host settings re-resolve when the published provider list changes (what agent defaults are checked
    /// against moved), not on a refresh that changes nothing, nor on the silent startup restore.
    @Test func aChangedProviderListRunsTheProvidersChangedHook() async throws {
        let gate = GatedEnvironment()
        let f = try await ManagerFixture.make(environment: { await gate.full() }, knownEnvironment: { await gate.known() })
        defer { f.temp.remove() }
        try Self.pathOnlyConfig(f)
        let stubPath = try StubClaude.path(in: f.temp.url)
        let calls = SettingsFilesWatcherTests.Calls()
        await f.agents.onProvidersChanged { calls.add() }
        await f.agents.refreshProviders(publish: false)
        #expect(calls.value == 0)
        await gate.land(["PATH": stubPath])
        await f.agents.refreshProviders()
        #expect(await waitFor { await f.store.providers.first?.available == true })
        #expect(await waitFor { calls.value == 1 })
        await f.agents.refreshProviders()
        #expect(calls.value == 1)
    }
}
