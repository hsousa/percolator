import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorCore

/// An account registry, a fake `claude` and a private process-group registry, for `AccountLoginService` tests.
struct LoginFixture {
    let temp: TempDir
    let accounts: AccountStore
    let fake: FakeClaude
    let registry: ProcessGroupRegistry

    /// How long a test login waits for the loopback link once the printed one is out: long enough for the fake to run
    /// `$BROWSER` right after it, short enough that the many tests whose CLI never calls it don't drag.
    static let loopbackGrace: Duration = .milliseconds(300)

    /// Where a test daemon's logins keep their `BROWSER` capture dirs (empty once every login ended).
    static func scratch(in temp: TempDir) -> URL { temp.url.appending(path: "login-scratch", directoryHint: .isDirectory) }

    /// The capture dirs left in the scratch directory.
    var scratchEntries: [String] { (try? FileManager.default.contentsOfDirectory(atPath: Self.scratch(in: temp).path)) ?? [] }

    static func make() async throws -> LoginFixture {
        let temp = try TempDir()
        let claudeHome = temp.url.appending(path: "claude-home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeHome, withIntermediateDirectories: true)
        let accounts = AccountStore(
            root: temp.url.appending(path: "accounts", directoryHint: .isDirectory),
            database: try testDatabase(in: temp.url), sharedClaudeDirectory: claudeHome, sharedClaudeJSON: temp.url.appending(path: "claude.json"), sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        await accounts.load()
        return LoginFixture(temp: temp, accounts: accounts, fake: try FakeClaude.make(in: temp.url), registry: ProcessGroupRegistry())
    }

    /// Logins running the fake `claude` (or none: `missingBinary`) in the temp dir, with test-sized timings. The shell
    /// environment carries a nesting marker so tests can see it stripped.
    /// `binary` replaces the fake as the resolver.
    func service(
        missingBinary: Bool = false, binary: AccountLoginService.BinaryResolver? = nil, urlTimeout: Duration = TestTiming.beyondTheTimeLimit,
        lifetime: Duration = AccountLoginService.lifetime, loopbackGrace: Duration = LoginFixture.loopbackGrace,
        pollInterval: Duration = .milliseconds(20), clock: any Clock<Duration> = ContinuousClock()
    ) -> AccountLoginService {
        let executable: URL? = missingBinary ? nil : fake.executable
        let resolver: AccountLoginService.BinaryResolver = binary ?? { executable }
        let environment = fake.environment.merging(["PATH": "/usr/bin:/bin", "HOME": temp.url.path, "CLAUDECODE": "1"]) { _, new in new }
        return AccountLoginService(
            store: accounts, binary: resolver, environment: { environment }, directory: temp.url, registry: registry,
            urlTimeout: urlTimeout, lifetime: lifetime, killGrace: .milliseconds(500), pollInterval: pollInterval,
            loopbackGrace: loopbackGrace, scratchDirectory: LoginFixture.scratch(in: temp), clock: clock
        )
    }
}

/// What a login reported through its callbacks, in order.
final class LoginReports: Sendable {
    enum Report: Equatable, Sendable {
        case needsCode
        case ended(AccountLoginService.End)
    }

    private let reports = Mutex<[Report]>([])

    var all: [Report] { reports.withLock { $0 } }
    var onNeedsCode: @Sendable () async -> Void { { [self] in reports.withLock { $0.append(.needsCode) } } }
    var onEnd: @Sendable (AccountLoginService.End) async -> Void { { [self] end in reports.withLock { $0.append(.ended(end)) } } }

    /// Polls until at least `count` reports arrived (the test's time limit bounds it).
    func wait(for count: Int) async -> [Report] {
        _ = await waitFor { all.count >= count }
        return all
    }
}

extension AccountLoginService {
    func start(_ account: AccountID, owner: UUID? = nil, loopback: Bool = true, reports: LoginReports) async throws -> String {
        try await start(account: account, owner: owner, loopback: loopback, onNeedsCode: reports.onNeedsCode, onEnd: reports.onEnd)
    }
}

/// Holds a slow `BinaryResolver` (or anything else) until `open`: callers wait on a continuation, not a clock.
final class Gate: Sendable {
    private struct State {
        var entered = 0
        var isOpen = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// How many callers reached `wait` so far.
    var entered: Int { state.withLock { $0.entered } }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resume = state.withLock { state -> Bool in
                state.entered += 1
                if state.isOpen { return true }
                state.waiters.append(continuation)
                return false
            }
            if resume { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isOpen = true
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }
}
