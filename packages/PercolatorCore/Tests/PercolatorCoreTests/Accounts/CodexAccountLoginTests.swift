import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// An account registry, a fake `codex` and a private process-group registry, for `CodexAccountLogin` tests. Login
/// scenarios are built in code (`CodexLoginScript`): the recorded handshake, then the account requests.
struct CodexLoginFixture {
    let temp: TempDir
    let accounts: AccountStore
    let fake: FakeCodex
    let registry: ProcessGroupRegistry

    static func make() async throws -> CodexLoginFixture {
        let temp = try TempDir()
        let accounts = AccountStore(
            root: temp.url.appending(path: "accounts", directoryHint: .isDirectory),
            database: try testDatabase(in: temp.url), sharedClaudeDirectory: temp.url.appending(path: "claude-home", directoryHint: .isDirectory),
            sharedClaudeJSON: temp.url.appending(path: "claude.json"),
            sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        await accounts.load()
        return CodexLoginFixture(temp: temp, accounts: accounts, fake: try FakeCodex.make(in: temp.url), registry: ProcessGroupRegistry())
    }

    func codexAccount(_ label: String = "Work") async throws -> Account {
        try await accounts.create(label: label, provider: .codex)
    }

    /// Logins running the fake `codex` (or none: `missingBinary`) in the temp dir, with test-sized timings.
    func service(
        missingBinary: Bool = false, binary: CodexAccountLogin.BinaryResolver? = nil, requestTimeout: Duration = .seconds(10),
        startTimeout: Duration? = nil, lifetime: Duration = CodexAccountLogin.lifetime, cancelTimeout: Duration = .seconds(2)
    ) -> CodexAccountLogin {
        let executable: URL? = missingBinary ? nil : fake.executable
        let resolver: CodexAccountLogin.BinaryResolver = binary ?? { executable }
        let environment = fake.environment.merging(["PATH": "/usr/bin:/bin", "HOME": temp.url.path, "CODEX_HOME": "/inherited"]) { _, new in new }
        return CodexAccountLogin(
            store: accounts, binary: resolver, environment: { environment }, directory: temp.url, registry: registry,
            requestTimeout: requestTimeout, startTimeout: startTimeout, lifetime: lifetime, cancelTimeout: cancelTimeout
        )
    }

    /// Every launch so far has exited and nothing is left in the registry.
    func everyLaunchGone() async -> Bool {
        await TerminalProbe.eventually {
            registry.live.isEmpty && fake.launchPIDs().indices.allSatisfy { fake.launchHasExited($0) }
        }
    }

    /// The `account/login/cancel` requests' `loginId`s sent so far.
    func cancelledLoginIDs() -> [String] {
        fake.stdinMessages().filter { $0["method"] == .string(CodexWire.accountLoginCancel) }.compactMap { $0["params"]?["loginId"]?.stringValue }
    }
}

/// Codex's side of a ChatGPT sign-in, as `FakeCodex` steps.
enum CodexLoginScript {
    static let url = "https://auth.openai.com/oauth/authorize?client_id=app_x&redirect_uri=http%3A%2F%2Flocalhost%3A1455%2Fauth%2Fcallback&state=s1"
    static let loginID = "4f6b1a2e-login"

    /// The handshake, then `account/login/start` answered with `url` and `loginID`.
    static func started(loginID: String = loginID, url: String = url) throws -> [String] {
        try CodexRecorded.preamble() + [
            "#request \(CodexWire.accountLoginStart)",
            CodexRecorded.answer(CodexWire.accountLoginStart, .object([
                "type": .string("chatgpt"), "loginId": .string(loginID), "authUrl": .string(url),
            ])),
        ]
    }

    /// The handshake, then `account/login/start` left unanswered (logged) until stdin closes.
    static func neverAnswered() throws -> [String] {
        try CodexRecorded.preamble() + ["#request \(CodexWire.accountLoginStart)", "#hang"]
    }

    static func completed(success: Bool, error: String? = nil, loginID: String? = loginID) -> String {
        let params: [String: JSONValue] = [
            "success": .bool(success), "error": error.map(JSONValue.string) ?? .null, "loginId": loginID.map(JSONValue.string) ?? .null,
        ]
        return String(decoding: CodexWire.line(.object(["method": .string(CodexWire.accountLoginCompleted), "params": .object(params)])).dropLast(), as: UTF8.self)
    }

    /// `account/login/cancel` read and answered, then idle until stdin closes.
    static let cancelAnswered = [
        "#request \(CodexWire.accountLoginCancel)",
        CodexRecorded.answer(CodexWire.accountLoginCancel, .object(["status": .string("canceled")])), "#hang",
    ]
}

extension CodexAccountLogin {
    func start(_ account: AccountID, owner: UUID? = nil, reports: LoginReports) async throws -> String {
        try await start(account: account, owner: owner, loopback: true, onNeedsCode: reports.onNeedsCode, onEnd: reports.onEnd)
    }
}

@Suite(.timeLimit(.minutes(1))) struct CodexAccountLoginTests {
    private func expectInterrupted(
        _ task: Task<String, any Error>, _ end: AccountLoginEnd, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        do {
            _ = try await task.value
            Issue.record("expected an interruption", sourceLocation: sourceLocation)
        } catch let error as AccountLoginInterrupted {
            #expect(error.end == end, sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
        }
    }

    private func expectLaunchFailed(
        _ body: () async throws -> String, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> String? {
        do {
            _ = try await body()
            Issue.record("expected launchFailed", sourceLocation: sourceLocation)
        } catch let error as ProtocolError {
            #expect(error.code == .launchFailed, sourceLocation: sourceLocation)
            return error.message
        } catch {
            Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
        }
        return nil
    }

    @Test(.timeLimit(.minutes(1)))
    func signsInUnderTheAccountsCodexHomeAndReturnsTheLink() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.started() + ["#waitfile done", CodexLoginScript.completed(success: true), "#hang"])
        let logins = f.service()
        let reports = LoginReports()

        #expect(try await logins.start(work.id, reports: reports) == CodexLoginScript.url)
        #expect(await logins.isRunning(work.id))
        #expect(await logins.isActive(work.id))
        #expect(f.fake.launches() == [["app-server", "--listen", "stdio://"]])
        let home = await f.accounts.credentialDirectory(work.id).path
        #expect(f.fake.launchCodexHomes().map { $0.map { URL(fileURLWithPath: $0).standardizedFileURL.path } } == [URL(fileURLWithPath: home).standardizedFileURL.path])
        let directory = try #require(f.fake.launchDirectories().first)
        #expect(URL(fileURLWithPath: directory).resolvingSymlinksInPath().path == f.temp.url.resolvingSymlinksInPath().path)
        let start = try #require(f.fake.stdinMessages().first { $0["method"] == .string(CodexWire.accountLoginStart) })
        #expect(start["params"] == .object(["type": .string("chatgpt")]))
        #expect(reports.all.isEmpty)

        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.succeeded)])
        #expect(await !logins.isRunning(work.id))
        #expect(await f.everyLaunchGone())
        // Codex has no manual-code flow: nothing ever asks for a code, and success sends no cancel.
        #expect(!reports.all.contains(.needsCode))
        #expect(f.cancelledLoginIDs().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        ("Token exchange failed: invalid_grant", "Token exchange failed: invalid_grant"), (nil, "Codex couldn't finish the sign-in."),
        ("", "Codex couldn't finish the sign-in."),
    ] as [(String?, String)])
    func aFailedCompletionCarriesCodexsMessage(_ error: String?, _ message: String) async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.started() + ["#waitfile done", CodexLoginScript.completed(success: false, error: error), "#hang"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.failed(message))])
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)))
    func aCompletionForAnotherLoginIsIgnoredAndOneWithoutAnIDCounts() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.started() + [
            CodexLoginScript.completed(success: false, error: "someone else's", loginID: "other-login"),
            "#waitfile done", CodexLoginScript.completed(success: true, loginID: nil), "#hang",
        ])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports.all.isEmpty)
        #expect(await logins.isRunning(work.id))
        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.succeeded)])
        try await Task.sleep(for: .milliseconds(100))
        #expect(reports.all == [.ended(.succeeded)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCompletionThatCameBeforeTheStartAnswerIsStillRead() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        var steps = try CodexLoginScript.started()
        steps.insert(CodexLoginScript.completed(success: true), at: steps.count - 1)
        try f.fake.enqueue(steps + ["#hang"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        #expect(await reports.wait(for: 1) == [.ended(.succeeded)])
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelSendsLoginCancelThenKillsTheProcess() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)

        #expect(await logins.cancel(work.id))
        #expect(reports.all == [.ended(.cancelled)])
        #expect(f.cancelledLoginIDs() == [CodexLoginScript.loginID])
        #expect(await !logins.isRunning(work.id))
        #expect(await f.everyLaunchGone())
        // A second cancel finds nothing and reports nothing more.
        #expect(await !logins.cancel(work.id))
        #expect(reports.all == [.ended(.cancelled)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelCodexNeverAnswersStillKillsTheProcess() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.started() + ["#hang"])
        let logins = f.service(cancelTimeout: .milliseconds(200))
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        #expect(await logins.cancel(work.id))
        #expect(reports.all == [.ended(.cancelled)])
        #expect(f.cancelledLoginIDs() == [CodexLoginScript.loginID])
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelBeforeTheLinkInterruptsStartAndSendsNoCancel() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.neverAnswered())
        let logins = f.service()
        let reports = LoginReports()
        let waiting = Task { try await logins.start(work.id, reports: reports) }
        #expect(try await f.fake.waitForStdinLine(containing: CodexWire.accountLoginStart) != nil)
        #expect(await logins.cancel(work.id))
        await expectInterrupted(waiting, .cancelled)
        #expect(reports.all.isEmpty)
        #expect(f.cancelledLoginIDs().isEmpty)
        #expect(await f.everyLaunchGone())
        #expect(await !logins.cancel(work.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondLoginReplacesTheFirst() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let logins = f.service()
        let first = LoginReports(), second = LoginReports()
        try f.fake.enqueue(try CodexLoginScript.started(loginID: "first") + CodexLoginScript.cancelAnswered)
        _ = try await logins.start(work.id, reports: first)
        try f.fake.enqueue(try CodexLoginScript.started(loginID: "second") + [
            "#waitfile done", CodexLoginScript.completed(success: true, loginID: "second"), "#hang",
        ])
        _ = try await logins.start(work.id, reports: second)

        #expect(await first.wait(for: 1) == [.ended(.replaced)])
        #expect(await TerminalProbe.eventually { f.fake.launchHasExited(0) })
        #expect(f.cancelledLoginIDs() == ["first"])
        try f.fake.touch("done")
        #expect(await second.wait(for: 1) == [.ended(.succeeded)])
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoginReplacedBeforeItsLinkIsInterrupted() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let logins = f.service()
        try f.fake.enqueue(try CodexLoginScript.neverAnswered())
        let waiting = Task { try await logins.start(work.id, reports: LoginReports()) }
        #expect(try await f.fake.waitForStdinLine(containing: CodexWire.accountLoginStart) != nil)
        try f.fake.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        _ = try await logins.start(work.id, reports: LoginReports())
        await expectInterrupted(waiting, .replaced)
        #expect(await TerminalProbe.eventually { f.fake.launchHasExited(0) })
        #expect(await logins.isRunning(work.id))
        _ = await logins.cancel(work.id)
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)))
    func aStartThatCantLaunchLeavesTheRunningLoginAlone() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let broken = f.temp.url.appending(path: "not-executable")
        try Data("#!/bin/sh\n".utf8).write(to: broken)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: broken.path)
        let binary = Mutex(f.fake.executable)
        let logins = f.service(binary: { binary.withLock { $0 } })
        let running = LoginReports()
        try f.fake.enqueue(try CodexLoginScript.started() + ["#waitfile done", CodexLoginScript.completed(success: true), "#hang"])
        _ = try await logins.start(work.id, reports: running)

        binary.withLock { $0 = broken }
        let message = await expectLaunchFailed { try await logins.start(work.id, reports: LoginReports()) }
        #expect(message?.contains("not-executable") == true)
        #expect(await logins.isRunning(work.id))
        #expect(running.all.isEmpty)
        try f.fake.touch("done")
        #expect(await running.wait(for: 1) == [.ended(.succeeded)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aConnectionEndingCancelsOnlyTheLoginsItOwns() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount("Work")
        let home = try await f.codexAccount("Home")
        let logins = f.service()
        let owned = LoginReports(), unowned = LoginReports()
        let connection = UUID()
        try f.fake.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        _ = try await logins.start(work.id, owner: connection, reports: owned)
        try f.fake.enqueue(try CodexLoginScript.started(loginID: "home") + CodexLoginScript.cancelAnswered)
        _ = try await logins.start(home.id, owner: nil, reports: unowned)

        await logins.connectionEnded(UUID())
        #expect(await logins.isRunning(work.id))
        await logins.connectionEnded(connection)
        #expect(owned.all == [.ended(.connectionLost)])
        #expect(await TerminalProbe.eventually { f.fake.launchHasExited(0) })
        #expect(await !logins.isRunning(work.id))
        #expect(await logins.isRunning(home.id))
        #expect(!f.fake.launchHasExited(1))
        _ = await logins.cancel(home.id)
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownReapsEveryLoginAndRefusesNewOnes() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount("Work")
        let home = try await f.codexAccount("Home")
        let logins = f.service()
        let linked = LoginReports()
        let connection = UUID()
        try f.fake.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        _ = try await logins.start(work.id, owner: connection, reports: linked)
        try f.fake.enqueue(try CodexLoginScript.neverAnswered())
        let waiting = Task { try await logins.start(home.id, reports: LoginReports()) }
        #expect(await TerminalProbe.eventually { f.fake.stdinLines().filter { $0.contains(CodexWire.accountLoginStart) }.count == 2 })

        await logins.beginShutdown()
        // A connection closing because the daemon stops is not a client giving up.
        await logins.connectionEnded(connection)
        #expect(await logins.isRunning(work.id))
        await logins.shutdown()
        #expect(linked.all == [.ended(.shutdown)])
        await expectInterrupted(waiting, .shutdown)
        #expect(await f.everyLaunchGone())
        do {
            _ = try await logins.start(work.id, reports: LoginReports())
            Issue.record("expected a refusal")
        } catch let error as AccountLoginInterrupted {
            #expect(error.end == .shutdown)
        }
        #expect(f.fake.launches().count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoginNobodyFinishesFailsAfterItsLifetimeAndIsCancelled() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        let logins = f.service(lifetime: .milliseconds(300))
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        #expect(await reports.wait(for: 1) == [.ended(.failed("The sign-in wasn't finished in time; try again."))])
        #expect(f.cancelledLoginIDs() == [CodexLoginScript.loginID])
        #expect(await f.everyLaunchGone())
        #expect(await !logins.isActive(work.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func codexExitingAfterTheLinkFailsTheLogin() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.started() + ["#waitfile done", "#exit 1"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.failed("codex exited before the sign-in finished."))])
        #expect(await f.everyLaunchGone())
        #expect(await !logins.isActive(work.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func codexExitingBeforeTheLinkFailsTheStart() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexRecorded.preamble() + ["#request \(CodexWire.accountLoginStart)", "#exit 3"])
        let logins = f.service()
        let reports = LoginReports()
        let message = await expectLaunchFailed { try await logins.start(work.id, reports: reports) }
        #expect(message == "codex exited before it handed out a sign-in link.")
        #expect(await !logins.isActive(work.id))
        #expect(await f.everyLaunchGone())
        #expect(reports.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func codexThatNeverInitializesFailsTheStart() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(["#hang"])
        let logins = f.service(requestTimeout: .milliseconds(500))
        let message = await expectLaunchFailed { try await logins.start(work.id, reports: LoginReports()) }
        #expect(message == "codex didn't start its app-server.")
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)))
    func aStartAnswerThatNeverComesFailsInTime() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.neverAnswered())
        // Only the start answer is short; spawn + `initialize` keep the generous default, so load can't fail the handshake first.
        let logins = f.service(startTimeout: .milliseconds(500))
        let message = await expectLaunchFailed { try await logins.start(work.id, reports: LoginReports()) }
        #expect(message?.hasPrefix("Codex didn't hand out a sign-in link") == true)
        #expect(await !logins.isActive(work.id))
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        JSONValue.object(["type": .string("apiKey")]),
        .object(["type": .string("chatgpt"), "loginId": .string("x"), "authUrl": .string("file:///etc/passwd")]),
        .object(["type": .string("chatgpt"), "authUrl": .string("https://auth.openai.com/x")]),
        .string("nonsense"),
    ])
    func aMalformedStartAnswerFailsTheStart(_ result: JSONValue) async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexRecorded.preamble() + [
            "#request \(CodexWire.accountLoginStart)", CodexRecorded.answer(CodexWire.accountLoginStart, result), "#hang",
        ])
        let logins = f.service()
        let message = await expectLaunchFailed { try await logins.start(work.id, reports: LoginReports()) }
        #expect(message == "Codex sent an unreadable sign-in answer")
        #expect(await !logins.isActive(work.id))
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedStartCarriesCodexsMessage() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexRecorded.preamble() + [
            "#request \(CodexWire.accountLoginStart)", CodexRecorded.refusal(CodexWire.accountLoginStart, "ChatGPT login is disabled"), "#hang",
        ])
        let logins = f.service()
        let message = await expectLaunchFailed { try await logins.start(work.id, reports: LoginReports()) }
        #expect(message == "ChatGPT login is disabled")
        #expect(await f.everyLaunchGone())
    }

    @Test func aMissingBinaryNamesTheSettingAndSpawnsNothing() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let message = await expectLaunchFailed { try await f.service(missingBinary: true).start(work.id, reports: LoginReports()) }
        #expect(message?.contains("codex.binaryPath") == true)
        #expect(f.fake.launches().isEmpty)
        #expect(f.registry.live.isEmpty)
    }

    /// ADR 0054: System signs in fresh, in its own Percolator-owned `CODEX_HOME`.
    @Test(.timeLimit(.minutes(1)))
    func theSystemAccountSignsInUnderItsOwnHome() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        try f.fake.enqueue(try CodexLoginScript.started() + [CodexLoginScript.completed(success: true), "#hang"])
        let logins = f.service()
        let reports = LoginReports()
        let systemID = Account.systemID(for: .codex)
        #expect(try await logins.start(systemID, reports: reports) == CodexLoginScript.url)
        #expect(await reports.wait(for: 1) == [.ended(.succeeded)])
        let home = f.temp.url.appending(path: "accounts/codex/default").standardizedFileURL.path
        #expect(f.fake.launchCodexHomes().map { $0.map { URL(fileURLWithPath: $0).standardizedFileURL.path } } == [home])
        #expect(await f.everyLaunchGone())
    }

    @Test func unknownAndOtherProvidersAccountsAreRefused() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let claude = try await f.accounts.create(label: "Claude")
        let logins = f.service()
        await expectAccountError(.accountUnavailable) { try await logins.start("default:gemini", reports: LoginReports()) }
        await expectAccountError(.accountUnavailable) { try await logins.start("ghost", reports: LoginReports()) }
        await expectAccountError(.accountUnavailable) { try await logins.start(claude.id, reports: LoginReports()) }
        #expect(f.fake.launches().isEmpty)
        #expect(await !logins.isActive("ghost"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aDeletedAccountDirectoryIsRecreatedForTheLogin() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let home = await f.accounts.credentialDirectory(work.id)
        _ = try await f.accounts.ensureConfigDir(work.id)
        try FileManager.default.removeItem(at: home)
        try f.fake.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        let logins = f.service()
        _ = try await logins.start(work.id, reports: LoginReports())
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: home.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        #expect(f.fake.launchCodexHomes().compactMap { $0 }.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == [home.standardizedFileURL.path])
        _ = await logins.cancel(work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func submitCodeIsAlwaysRefused() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let logins = f.service()
        await expectAccountError(.invalidRequest) { try await logins.submitCode(work.id, code: "abc") }
        try f.fake.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        _ = try await logins.start(work.id, reports: LoginReports())
        await expectAccountError(.invalidRequest) { try await logins.submitCode(work.id, code: "abc") }
        #expect(await logins.isRunning(work.id))
        _ = await logins.cancel(work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAbandonedRequestEndsItsLoginAsConnectionLost() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        try f.fake.enqueue(try CodexLoginScript.neverAnswered())
        let logins = f.service()
        let reports = LoginReports()
        let waiting = Task { try await logins.start(work.id, reports: reports) }
        #expect(try await f.fake.waitForStdinLine(containing: CodexWire.accountLoginStart) != nil)
        waiting.cancel()
        await expectInterrupted(waiting, .connectionLost)
        #expect(await !logins.isActive(work.id))
        #expect(await f.everyLaunchGone())
        #expect(reports.all.isEmpty)
    }

    private func heldService(_ f: CodexLoginFixture, gate: Gate) -> CodexAccountLogin {
        let executable = f.fake.executable
        return f.service(binary: {
            await gate.wait()
            return executable
        })
    }

    @Test(.timeLimit(.minutes(1)), arguments: [AccountLoginEnd.cancelled, .accountRemoved, .shutdown])
    func endingAStartStillResolvingLaunchesNothing(_ end: AccountLoginEnd) async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let gate = Gate()
        let logins = heldService(f, gate: gate)
        let waiting = Task { try await logins.start(work.id, reports: LoginReports()) }
        #expect(await TerminalProbe.eventually { gate.entered == 1 })
        #expect(await logins.isActive(work.id))

        if end == .shutdown { await logins.shutdown() } else { #expect(await logins.cancel(work.id, because: end)) }
        gate.open()
        await expectInterrupted(waiting, end)
        #expect(f.fake.launches().isEmpty)
        #expect(f.registry.live.isEmpty)
        #expect(await !logins.isActive(work.id))
    }

    /// A start whose app-server is spawned but holds `initialize` (blocked before the preamble), once it is launch `index`.
    private func startHeldInOpen(
        _ f: CodexLoginFixture, _ logins: CodexAccountLogin, _ account: AccountID, owner: UUID? = nil, index: Int = 0
    ) async throws -> Task<String, any Error> {
        try f.fake.enqueue(["#waitfile never"] + (try CodexLoginScript.started()) + CodexLoginScript.cancelAnswered)
        let task = Task { try await logins.start(account, owner: owner, reports: LoginReports()) }
        // Its scenario taken (the pid is logged before that), so a later launch can't get it.
        #expect(await TerminalProbe.eventually {
            f.fake.launchPIDs().count == index + 1
                && ((try? FileManager.default.contentsOfDirectory(atPath: f.fake.directory.path)) ?? []).allSatisfy { !$0.hasSuffix(".scenario") }
        })
        #expect(!f.fake.launchHasExited(index), "the held app-server runs")
        #expect(await logins.isActive(account))
        return task
    }

    /// The process is gone the moment the call that ended it returns: no app-server outlives it.
    @Test(.timeLimit(.minutes(1)), arguments: [AccountLoginEnd.cancelled, .accountRemoved, .connectionLost, .shutdown])
    func endingAStartWhileItsAppServerStartsReapsItBeforeReturning(_ end: AccountLoginEnd) async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let logins = f.service()
        let connection = UUID()
        let waiting = try await startHeldInOpen(f, logins, work.id, owner: connection)

        switch end {
        case .shutdown: await logins.shutdown()
        case .connectionLost: await logins.connectionEnded(connection)
        default: #expect(await logins.cancel(work.id, because: end))
        }
        #expect(f.fake.launchHasExited(0))
        // The group entry goes once the registry sees it empty (the leader is already reaped).
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
        await expectInterrupted(waiting, end)
        #expect(await !logins.isActive(work.id))
        #expect(!f.fake.stdinLines().contains { $0.contains(CodexWire.accountLoginStart) })
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewerStartReplacesOneWhoseAppServerIsStarting() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let logins = f.service()
        let first = try await startHeldInOpen(f, logins, work.id)
        try f.fake.enqueue(try CodexLoginScript.started(loginID: "second") + CodexLoginScript.cancelAnswered)

        #expect(try await logins.start(work.id, reports: LoginReports()) == CodexLoginScript.url)
        await expectInterrupted(first, .replaced)
        #expect(f.fake.launchHasExited(0))
        #expect(!f.fake.launchHasExited(1))
        #expect(await logins.isRunning(work.id))
        _ = await logins.cancel(work.id)
        #expect(await f.everyLaunchGone())
    }

    @Test(.timeLimit(.minutes(1)))
    func anAbandonedRequestWhileTheAppServerStartsReapsIt() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let logins = f.service()
        let waiting = try await startHeldInOpen(f, logins, work.id)
        waiting.cancel()
        await expectInterrupted(waiting, .connectionLost)
        #expect(f.fake.launchHasExited(0))
        // The group entry goes once the registry sees it empty (the leader is already reaped).
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
        #expect(await !logins.isActive(work.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewerStartReplacesOneStillResolving() async throws {
        let f = try await CodexLoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.codexAccount()
        let gate = Gate()
        let logins = heldService(f, gate: gate)
        let first = Task { try await logins.start(work.id, reports: LoginReports()) }
        #expect(await TerminalProbe.eventually { gate.entered == 1 })
        let second = Task { try await logins.start(work.id, reports: LoginReports()) }
        #expect(await TerminalProbe.eventually { gate.entered == 2 })
        try f.fake.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        gate.open()
        await expectInterrupted(first, .replaced)
        #expect(try await second.value == CodexLoginScript.url)
        #expect(f.fake.launches().count == 1)
        _ = await logins.cancel(work.id)
        #expect(await f.everyLaunchGone())
    }
}
