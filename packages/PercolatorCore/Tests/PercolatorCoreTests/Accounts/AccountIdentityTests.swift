import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// A `CommandRunning` that records each call and answers from `reply` without spawning anything.
final class StubRunner: CommandRunning {
    struct Call: Sendable {
        let executable: URL
        let arguments: [String]
        let environment: [String: String]?
        let timeout: Duration?
    }

    private let reply: @Sendable () throws -> CommandResult
    private let recorded = Mutex<[Call]>([])

    init(reply: @escaping @Sendable () throws -> CommandResult) { self.reply = reply }

    convenience init(status: Int32, stdout: String) {
        self.init { CommandResult(status: status, stdout: stdout, stderr: "") }
    }

    var calls: [Call] { recorded.withLock { $0 } }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        recorded.withLock { $0.append(Call(executable: executable, arguments: arguments, environment: environment, timeout: timeout)) }
        return try reply()
    }
}

/// Writes a signed-in `.claude.json` (as Claude leaves it after `/login`) into `directory`.
func writeSignedInClaudeJSON(to directory: URL, email: String = "ada@example.com", org: String = "Analytical Engines") throws {
    let json = #"""
    {"numStartups": 3, "oauthAccount": {"accountUuid": "u-1", "emailAddress": "\#(email)", "organizationName": "\#(org)",
     "organizationType": "claude_max", "billingType": "stripe_subscription", "displayName": "Ada"}}
    """#
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try json.write(to: directory.appending(path: ".claude.json"), atomically: true, encoding: .utf8)
}

@Suite struct AccountIdentityTests {
    // MARK: fromConfigFile

    @Test func readsTheSignedInAccountFromTheConfigFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try writeSignedInClaudeJSON(to: temp.url)
        let identity = AccountIdentityReader.fromConfigFile(temp.url)
        #expect(identity == AccountIdentity(email: "ada@example.com", orgName: "Analytical Engines", subscriptionType: "max"))
    }

    @Test func prefersAnExplicitSubscriptionTypeInTheConfigFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let json = #"{"oauthAccount": {"emailAddress": "a@b.c", "subscriptionType": "pro", "organizationType": "claude_max"}}"#
        try json.write(to: temp.url.appending(path: ".claude.json"), atomically: true, encoding: .utf8)
        #expect(AccountIdentityReader.fromConfigFile(temp.url) == AccountIdentity(email: "a@b.c", orgName: nil, subscriptionType: "pro"))
    }

    @Test func aConfigFileWithoutALoginReadsAsNothing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(AccountIdentityReader.fromConfigFile(temp.url) == nil)
        let file = temp.url.appending(path: ".claude.json")
        try #"{"numStartups": 1}"#.write(to: file, atomically: true, encoding: .utf8)
        #expect(AccountIdentityReader.fromConfigFile(temp.url) == nil)
        try "not json".write(to: file, atomically: true, encoding: .utf8)
        #expect(AccountIdentityReader.fromConfigFile(temp.url) == nil)
        try #"{"oauthAccount": {}}"#.write(to: file, atomically: true, encoding: .utf8)
        #expect(AccountIdentityReader.fromConfigFile(temp.url) == nil)
    }

    // MARK: fromAuthStatus

    @Test func parsesASignedInAuthStatus() {
        let json = #"""
        {"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty", "email": "ada@example.com",
         "orgId": "o-1", "orgName": "Analytical Engines", "subscriptionType": "max"}
        """#
        #expect(AccountIdentityReader.fromAuthStatus(Data(json.utf8))
            == AccountIdentity(email: "ada@example.com", orgName: "Analytical Engines", subscriptionType: "max"))
    }

    @Test func toleratesMissingKeysInTheAuthStatus() {
        #expect(AccountIdentityReader.fromAuthStatus(Data(#"{"loggedIn": true, "email": "a@b.c"}"#.utf8))
            == AccountIdentity(email: "a@b.c", orgName: nil, subscriptionType: nil))
    }

    @Test func aSignedOutOrGarbledAuthStatusReadsAsNothing() {
        #expect(AccountIdentityReader.fromAuthStatus(Data(#"{"loggedIn": false}"#.utf8)) == nil)
        #expect(AccountIdentityReader.fromAuthStatus(Data(#"{"email": "a@b.c"}"#.utf8)) == nil)
        #expect(AccountIdentityReader.fromAuthStatus(Data("Logged in as a@b.c".utf8)) == nil)
        #expect(AccountIdentityReader.fromAuthStatus(Data("[1, 2]".utf8)) == nil)
        #expect(AccountIdentityReader.fromAuthStatus(Data()) == nil)
    }

    // MARK: AuthFailureDetector

    @Test(arguments: [
        "OAuth token expired",
        "API Error: 401 {\"error\":{\"message\":\"OAuth token has expired\"}} · oauth TOKEN EXPIRED",
        "OAuth session expired, sign in again",
        "error: invalid_grant",
        "Failed to authenticate. API Error: 401",
        "{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\"}}",
        "Invalid API key · Please run /login",
        "Please run `/login` to continue",
        "The token has been revoked",
        "Your OAuth token could not be refreshed",
    ])
    func detectsAuthFailures(_ text: String) {
        #expect(AuthFailureDetector.isAuthFailure(text))
    }

    @Test(arguments: [
        "", "port 4291 in use", "rate limit exceeded", "API Error: 529 overloaded", "Claude exited with status 1",
        "You can log in later", "token count exceeded",
    ])
    func ignoresOtherFailures(_ text: String) {
        #expect(!AuthFailureDetector.isAuthFailure(text))
    }

    /// Phrases that also turn up in MCP servers' and tools' own errors, or in the model's prose, must not ask the person
    /// to sign in again.
    @Test(arguments: [
        "MCP server \"github\": OAuth token expired",
        "mcp__linear__list_issues failed: invalid_grant",
        "Failed to authenticate with the GitHub API",
        "Tool error: failed to authenticate (ssh key rejected)",
        "Your Google Drive token could not be refreshed",
        "Error: connect ECONNREFUSED; could not be refreshed",
        String(repeating: "I looked into the login flow and the issue seems unrelated. ", count: 12) + "OAuth token expired",
        "OAuth token expired " + String(repeating: "and here is a long explanation of what went wrong. ", count: 14),
    ])
    func ignoresLookalikes(_ text: String) {
        #expect(!AuthFailureDetector.isAuthFailure(text))
    }

    @Test func stderrIsJudgedByItsTail() {
        let noise = String(repeating: "debug: loading plugin cache\n", count: 60)
        #expect(AuthFailureDetector.isAuthFailure(stderr: noise + "API Error: 401 OAuth token has expired. Please run /login\n"))
        #expect(!AuthFailureDetector.isAuthFailure(stderr: "OAuth token expired\n" + noise))
        #expect(!AuthFailureDetector.isAuthFailure(stderr: noise + "MCP server slack: Failed to authenticate (OAuth)\n"))
        #expect(!AuthFailureDetector.isAuthFailure(stderr: ""))
    }
}

@Suite struct AccountRefreshTests {
    private static let signedIn = #"{"loggedIn": true, "email": "grace@example.com", "orgName": "Navy", "subscriptionType": "pro"}"#

    private func service(_ f: ManagerFixture, runner: any CommandRunning, binary: URL? = URL(fileURLWithPath: "/opt/claude")) -> AccountService {
        AccountService(
            store: f.accounts, state: f.store, terminals: f.terminals, sessions: f.manager, runner: runner,
            binary: { binary }, environment: { ["PATH": "/usr/bin:/bin", "HOME": "/Users/ada", "CLAUDECODE": "1"] },
            hostID: ManagerFixture.host
        )
    }

    @Test func refreshReadsTheAuthStatusUnderTheAccountAndClearsNeedsReauth() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.update(work.id) { $0.needsReauth = true }
        let runner = StubRunner(status: 0, stdout: Self.signedIn)
        var events = f.hub.subscribe().makeAsyncIterator()

        let refreshed = try await service(f, runner: runner).refresh(work.id)

        #expect(refreshed.email == "grace@example.com")
        #expect(refreshed.orgName == "Navy")
        #expect(refreshed.subscriptionType == "pro")
        #expect(!refreshed.needsReauth)
        #expect(await f.accounts.account(work.id) == refreshed)
        #expect(await nextAccounts(&events) == [refreshed])

        let call = try #require(runner.calls.first)
        #expect(call.executable.path == "/opt/claude")
        #expect(call.arguments == ["auth", "status", "--json"])
        #expect(call.timeout == .seconds(15))
        let environment = try #require(call.environment)
        #expect(environment[AccountEnvironment.configVariable] == (await f.accounts.configDirectory(work.id)).path)
        #expect(environment[AccountEnvironment.credentialVariable] == (await f.accounts.credentialDirectory(work.id)).path)
        #expect(environment["PATH"] == "/usr/bin:/bin")
        #expect(environment["CLAUDECODE"] == nil)
    }

    @Test(arguments: [
        StubOutcome.exit(1, "{\"loggedIn\": true, \"email\": \"x@y.z\"}"),
        StubOutcome.exit(0, "Usage: claude auth [command]"),
        StubOutcome.timedOut,
    ])
    func refreshFallsBackToTheConfigFile(_ outcome: StubOutcome) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.update(work.id) { $0.needsReauth = true }
        let config = try await f.accounts.ensureConfigDir(work.id)
        try writeSignedInClaudeJSON(to: config)

        let refreshed = try await service(f, runner: StubRunner(reply: outcome.reply)).refresh(work.id)
        #expect(refreshed.email == "ada@example.com")
        #expect(refreshed.orgName == "Analytical Engines")
        #expect(refreshed.subscriptionType == "max")
        #expect(!refreshed.needsReauth)
    }

    @Test func anExplicitSignedOutAuthStatusIsFinal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let before = try await f.accounts.update(work.id) {
            $0.email = "old@example.com"
            $0.needsReauth = true
        }
        // A stale login in the config file must not win over Claude saying it's signed out.
        try writeSignedInClaudeJSON(to: try await f.accounts.ensureConfigDir(work.id))

        let refreshed = try await service(f, runner: StubRunner(status: 0, stdout: #"{"loggedIn": false}"#)).refresh(work.id)
        #expect(refreshed == before)
        #expect(refreshed.needsReauth)
        #expect(await f.accounts.account(work.id) == before)
    }

    @Test func refreshWithoutClaudeStillReadsTheConfigFile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try writeSignedInClaudeJSON(to: try await f.accounts.ensureConfigDir(work.id))
        let runner = StubRunner(status: 0, stdout: Self.signedIn)
        let refreshed = try await service(f, runner: runner, binary: nil).refresh(work.id)
        #expect(refreshed.email == "ada@example.com")
        #expect(runner.calls.isEmpty)
    }

    @Test func refreshLeavesTheIdentityAloneWhenNothingCanBeRead() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let before = try await f.accounts.update(work.id) {
            $0.email = "old@example.com"
            $0.needsReauth = true
        }
        let refreshed = try await service(f, runner: StubRunner(status: 1, stdout: "")).refresh(work.id)
        #expect(refreshed == before)
        #expect(await f.accounts.account(work.id) == before)
        await expectAccountError(.notFound) { try await service(f, runner: StubRunner(status: 1, stdout: "")).refresh("ghost") }
    }

    @Test(.timeLimit(.minutes(1)))
    func theLoginTerminalExitingRefreshesTheAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let accountService = AccountService(
            store: f.accounts, state: f.store, terminals: f.terminals, sessions: f.manager,
            runner: StubRunner(status: 0, stdout: Self.signedIn), binary: { f.shell.executable }, hostID: ManagerFixture.host
        )
        var events = f.hub.subscribe().makeAsyncIterator()
        let info = try await accountService.loginTerminal(work.id, cols: 80, rows: 24)
        let watch = LoginWatch(try await f.terminals.attach(info.id))
        await watch.probe.waitFor("READY")
        _ = await f.terminals.write(Data("exit 0\n".utf8), to: info.id)

        let published = await nextAccounts(&events)
        #expect(published?.first?.email == "grace@example.com")
        #expect(await f.accounts.account(work.id)?.email == "grace@example.com")
        try await f.terminals.close(info.id)
    }
}

extension AccountRefreshTests {
    /// The Mac sheet's Done closes a login terminal that may still be running and no longer refreshes the account
    /// itself: the close must refresh it in the daemon.
    @Test(.timeLimit(.minutes(1)))
    func closingARunningLoginTerminalRefreshesTheAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let accountService = AccountService(
            store: f.accounts, state: f.store, terminals: f.terminals, sessions: f.manager,
            runner: StubRunner(status: 0, stdout: #"{"loggedIn": true, "email": "grace@example.com"}"#),
            binary: { f.shell.executable }, hostID: ManagerFixture.host
        )
        var events = f.hub.subscribe().makeAsyncIterator()
        let info = try await accountService.loginTerminal(work.id, cols: 80, rows: 24)
        let watch = LoginWatch(try await f.terminals.attach(info.id))
        await watch.probe.waitFor("READY")

        try await f.terminals.close(info.id)
        #expect(await nextAccounts(&events)?.first?.email == "grace@example.com")
    }
}

/// What a stubbed `claude auth status` does.
enum StubOutcome: Sendable, CustomTestStringConvertible {
    case exit(Int32, String)
    case timedOut

    var reply: @Sendable () throws -> CommandResult {
        switch self {
        case let .exit(status, stdout): { CommandResult(status: status, stdout: stdout, stderr: "") }
        case .timedOut: { throw CommandTimedOut(timeout: .seconds(15)) }
        }
    }

    var testDescription: String {
        switch self {
        case let .exit(status, stdout): "exit \(status): \(stdout)"
        case .timedOut: "timed out"
        }
    }
}

/// The next `accounts` event, skipping everything else.
func nextAccounts(_ events: inout AsyncStream<SequencedEvent>.Iterator) async -> [Account]? {
    while let event = await events.next() {
        if case let .accountsUpdated(accounts) = event.event { return accounts }
    }
    return nil
}
