import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

extension ManagerFixture {
    /// Codex sign-ins for this fixture's accounts: `fake` in the temp dir, on the fixture's private registry.
    func codexLoginService(_ fake: FakeCodex, lifetime: Duration = CodexAccountLogin.lifetime) -> CodexAccountLogin {
        let executable = fake.executable
        let environment = fake.environment.merging(["PATH": "/usr/bin:/bin", "HOME": temp.url.path]) { _, new in new }
        return CodexAccountLogin(
            store: accounts, binary: { executable }, environment: { environment }, directory: temp.url, registry: registry,
            requestTimeout: TestTiming.beyondTheTimeLimit, lifetime: lifetime, cancelTimeout: .seconds(2)
        )
    }

    /// `accountService` with Claude's sign-in (`logins`, the fake `claude`) and Codex's (`codex`).
    func accountService(
        codex: CodexAccountLogin, logins: AccountLoginService? = nil, runner: any CommandRunning = StubRunner(status: 1, stdout: ""),
        onSignedIn: (@Sendable (AccountID, ProviderID) async -> Void)? = nil
    ) -> AccountService {
        AccountService(
            store: accounts, state: store, sessions: manager, logins: logins ?? loginService(), providerLogins: [.codex: codex],
            runner: runner, binary: { URL(fileURLWithPath: "/opt/claude") }, environment: { ["PATH": "/usr/bin:/bin"] },
            onSignedIn: onSignedIn
        )
    }
}

/// `AccountService` routing a Codex account's sign-in to `CodexAccountLogin`: results, `isNewAccount` cleanup, no
/// `account.loginNeedsCode`, refused codes, removal mid-login; Claude's sign-in alongside it unchanged.
@Suite(.timeLimit(.minutes(1))) struct CodexLoginFlowTests {
    private static let sentinel: AccountID = "sentinel"

    private func markEnd(_ f: ManagerFixture) async {
        await f.store.publishNotice(.accountLoginNeedsCode(AccountTarget(accountID: Self.sentinel)))
    }

    private struct Rig {
        let f: ManagerFixture
        let codex: FakeCodex
        let logins: CodexAccountLogin
        let service: AccountService
    }

    private func rig(
        lifetime: Duration = CodexAccountLogin.lifetime, onSignedIn: (@Sendable (AccountID, ProviderID) async -> Void)? = nil
    ) async throws -> Rig {
        let f = try await ManagerFixture.make()
        let codex = try FakeCodex.make(in: f.temp.url)
        let logins = f.codexLoginService(codex, lifetime: lifetime)
        return Rig(f: f, codex: codex, logins: logins, service: f.accountService(codex: logins, onSignedIn: onSignedIn))
    }

    private func noLoginNeedsCode(_ events: [Event]) -> Bool {
        !events.contains { if case .accountLoginNeedsCode = $0 { true } else { false } }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSuccessfulLoginReportsOkKeepsTheNewAccountAndAsksForAProbe() async throws {
        let probed = Mutex<[String]>([])
        let r = try await rig(onSignedIn: { id, provider in probed.withLock { $0.append("\(id) \(provider.rawValue)") } })
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try CodexLoginScript.started() + ["#waitfile done", CodexLoginScript.completed(success: true), "#hang"])
        var events = r.f.hub.subscribe().makeAsyncIterator()

        #expect(try await r.service.login(work.id, isNewAccount: true, connection: UUID(), loopback: true) == CodexLoginScript.url)
        try r.codex.touch("done")
        let seen = await events.eventsThroughLoginResult()
        #expect(seen.last == .accountLoginResult(AccountLoginResult(accountID: work.id, ok: true)))
        #expect(noLoginNeedsCode(seen))
        #expect(await r.f.accounts.account(work.id) != nil)
        #expect(await TerminalProbe.eventually { probed.withLock { $0 } == ["\(work.id) codex"] })
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty })
        // Claude's fake never ran.
        #expect(r.f.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedLoginOfANewAccountRemovesItThenReportsCodexsMessage() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try CodexLoginScript.started() + [
            "#waitfile done", CodexLoginScript.completed(success: false, error: "Token exchange failed"), "#hang",
        ])
        var events = r.f.hub.subscribe().makeAsyncIterator()
        _ = try await r.service.login(work.id, isNewAccount: true, connection: nil, loopback: true)
        try r.codex.touch("done")
        #expect(await events.eventsThroughLoginResult() == [
            .accountsUpdated([]), .accountLoginResult(AccountLoginResult(accountID: work.id, ok: false, error: "Token exchange failed")),
        ])
        #expect(await r.f.accounts.account(work.id) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedReloginKeepsTheAccount() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try CodexLoginScript.started() + ["#waitfile done", CodexLoginScript.completed(success: false, error: "nope"), "#hang"])
        var events = r.f.hub.subscribe().makeAsyncIterator()
        _ = try await r.service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        try r.codex.touch("done")
        #expect(await events.eventsThroughLoginResult() == [.accountLoginResult(AccountLoginResult(accountID: work.id, ok: false, error: "nope"))])
        #expect(await r.f.accounts.account(work.id) == work)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingPublishesNoResultSendsTheCancelAndRemovesOnlyANewAccount() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        let home = try await r.service.create(label: "Home", provider: .codex)
        var events = r.f.hub.subscribe().makeAsyncIterator()

        try r.codex.enqueue(try CodexLoginScript.started(loginID: "work") + CodexLoginScript.cancelAnswered)
        _ = try await r.service.login(work.id, isNewAccount: true, connection: nil, loopback: true)
        await r.service.cancelLogin(work.id)
        try r.codex.enqueue(try CodexLoginScript.started(loginID: "home") + CodexLoginScript.cancelAnswered)
        _ = try await r.service.login(home.id, isNewAccount: false, connection: nil, loopback: true)
        await r.service.cancelLogin(home.id)
        // A second cancel finds nothing.
        await r.service.cancelLogin(home.id)
        await markEnd(r.f)

        #expect(await events.events(until: Self.sentinel) == [.accountsUpdated([home])])
        #expect(await r.f.accounts.account(work.id) == nil)
        #expect(await r.f.accounts.account(home.id) == home)
        let cancels = r.codex.stdinMessages().filter { $0["method"] == .string(CodexWire.accountLoginCancel) }
        #expect(cancels.compactMap { $0["params"]?["loginId"]?.stringValue } == ["work", "home"])
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func theConnectionEndingRemovesANewAccountButNotAReloginsAccount() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        let home = try await r.service.create(label: "Home", provider: .codex)
        let connection = UUID()
        try r.codex.enqueue(try CodexLoginScript.started(loginID: "work") + CodexLoginScript.cancelAnswered)
        _ = try await r.service.login(work.id, isNewAccount: true, connection: connection, loopback: true)
        try r.codex.enqueue(try CodexLoginScript.started(loginID: "home") + CodexLoginScript.cancelAnswered)
        _ = try await r.service.login(home.id, isNewAccount: false, connection: connection, loopback: true)

        await r.service.connectionEnded(connection)
        #expect(await r.f.accounts.account(work.id) == nil)
        #expect(await !r.logins.isRunning(work.id))
        #expect(await r.logins.isRunning(home.id))
        await r.service.cancelLogin(home.id)
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aTimedOutLoginOfANewAccountRemovesItAndReportsTheFailure() async throws {
        let r = try await rig(lifetime: .milliseconds(300))
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        var events = r.f.hub.subscribe().makeAsyncIterator()
        _ = try await r.service.login(work.id, isNewAccount: true, connection: nil, loopback: true)
        #expect(await events.eventsThroughLoginResult() == [
            .accountsUpdated([]),
            .accountLoginResult(AccountLoginResult(accountID: work.id, ok: false, error: "The sign-in wasn't finished in time; try again.")),
        ])
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aStartFailureRemovesANewAccountAndPublishesNoResult() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try CodexRecorded.preamble() + ["#request \(CodexWire.accountLoginStart)", "#exit 1"])
        var events = r.f.hub.subscribe().makeAsyncIterator()
        await expectAccountError(.launchFailed) { try await r.service.login(work.id, isNewAccount: true, connection: nil, loopback: true) }
        await markEnd(r.f)
        #expect(await events.events(until: Self.sentinel) == [.accountsUpdated([])])
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAnAccountMidLoginReapsItWithoutAResult() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        _ = try await r.service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        var events = r.f.hub.subscribe().makeAsyncIterator()

        try await r.service.remove(work.id, force: false)
        await markEnd(r.f)
        #expect(await events.events(until: Self.sentinel) == [.accountsUpdated([])])
        #expect(await !r.logins.isActive(work.id))
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty && r.codex.launchHasExited(0) })
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAnAccountBeforeTheLinkFailsTheLoginAsRemoved() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try CodexLoginScript.neverAnswered())
        let login = Task { try await r.service.login(work.id, isNewAccount: true, connection: nil, loopback: true) }
        #expect(try await r.codex.waitForStdinLine(containing: CodexWire.accountLoginStart) != nil)
        try await r.service.remove(work.id, force: false)
        do {
            _ = try await login.value
            Issue.record("expected an interruption")
        } catch let error as ProtocolError {
            #expect(error == AccountLoginEnd.accountRemoved.interruption)
        }
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAnAccountWhileItsAppServerStartsReapsItBeforeRemoveReturns() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(["#waitfile never"] + (try CodexLoginScript.started()) + CodexLoginScript.cancelAnswered)
        let login = Task { try await r.service.login(work.id, isNewAccount: true, connection: nil, loopback: true) }
        #expect(await TerminalProbe.eventually { r.codex.launchPIDs().count == 1 })
        try await r.service.remove(work.id, force: false)
        #expect(r.codex.launchHasExited(0))
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty })
        do {
            _ = try await login.value
            Issue.record("expected an interruption")
        } catch let error as ProtocolError {
            #expect(error == AccountLoginEnd.accountRemoved.interruption)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownWhileAnAppServerStartsReapsItBeforeReturning() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(["#waitfile never"] + (try CodexLoginScript.started()) + CodexLoginScript.cancelAnswered)
        let login = Task { try await r.service.login(work.id, isNewAccount: true, connection: nil, loopback: true) }
        #expect(await TerminalProbe.eventually { r.codex.launchPIDs().count == 1 })
        await r.service.beginShutdown()
        await r.service.shutdown()
        #expect(r.codex.launchHasExited(0))
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty })
        do {
            _ = try await login.value
            Issue.record("expected an interruption")
        } catch let error as ProtocolError {
            #expect(error == AccountLoginEnd.shutdown.interruption)
        }
        #expect(await r.f.accounts.account(work.id) != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func submittingACodeForACodexAccountIsRefused() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        await expectAccountError(.invalidRequest) { try await r.service.submitLoginCode(work.id, code: "abc") }
        try r.codex.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        _ = try await r.service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        await expectAccountError(.invalidRequest) { try await r.service.submitLoginCode(work.id, code: "abc") }
        // Nothing reached Claude's fake.
        #expect(r.f.fake.launches().isEmpty)
        await r.service.cancelLogin(work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProviderWithoutASignInIsRefused() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let other = try await r.service.create(label: "Other", provider: ProviderID(rawValue: "gemini"))
        await expectAccountError(.invalidRequest) { try await r.service.login(other.id, isNewAccount: true, connection: nil, loopback: true) }
        await expectAccountError(.invalidRequest) { try await r.service.submitLoginCode(other.id, code: "abc") }
        #expect(r.f.fake.launches().isEmpty)
        #expect(r.codex.launches().isEmpty)
        // A refused start never takes the account with it.
        #expect(await r.f.accounts.account(other.id) != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownReapsCodexAndClaudeLoginsAndKeepsNewAccounts() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let codexAccount = try await r.service.create(label: "Work", provider: .codex)
        let claudeAccount = try await r.service.create(label: "Home")
        let connection = UUID()
        try r.codex.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        _ = try await r.service.login(codexAccount.id, isNewAccount: true, connection: connection, loopback: true)
        try r.f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await r.service.login(claudeAccount.id, isNewAccount: true, connection: connection, loopback: true)
        var events = r.f.hub.subscribe().makeAsyncIterator()

        await r.service.beginShutdown()
        await r.service.connectionEnded(connection)
        await r.service.shutdown()
        await markEnd(r.f)
        #expect(await events.events(until: Self.sentinel).isEmpty)
        #expect(await r.f.accounts.account(codexAccount.id) != nil)
        #expect(await r.f.accounts.account(claudeAccount.id) != nil)
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func theRequestHandlerRoutesEachAccountsLoginToItsProvider() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let claudeLogins = r.f.loginService()
        let service = r.f.accountService(codex: r.logins, logins: claudeLogins)
        let h = RequestHandler(
            manager: r.f.manager, store: r.f.store, agents: r.f.agents, terminals: r.f.terminals, accounts: service,
            hostID: ManagerFixture.host, gate: .test
        )
        guard case let .account(codexAccount) = await h.handle(.accountCreate(AccountCreateParams(label: "Codex", provider: .codex))),
              case let .account(claudeAccount) = await h.handle(.accountCreate(AccountCreateParams(label: "Claude")))
        else { Issue.record("expected accounts"); return }

        try r.codex.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        guard case let .accountLoginURL(codexLink) = await h.handle(.accountLogin(AccountLoginParams(accountID: codexAccount.id, isNewAccount: false))) else {
            Issue.record("expected Codex's sign-in link"); return
        }
        #expect(codexLink == CodexLoginScript.url)
        try r.f.fake.enqueue(FakeLine.loginOpening + ["#partial Paste code here if prompted > ", "#await", "#waitfile done", "#exit 0"])
        guard case let .accountLoginURL(claudeLink) = await h.handle(.accountLogin(AccountLoginParams(accountID: claudeAccount.id, isNewAccount: false))) else {
            Issue.record("expected Claude's sign-in link"); return
        }
        #expect(claudeLink == FakeLine.loginURL)
        #expect(await r.logins.isRunning(codexAccount.id))
        #expect(await !r.logins.isActive(claudeAccount.id))
        #expect(await claudeLogins.isRunning(claudeAccount.id))
        #expect(await !claudeLogins.isActive(codexAccount.id))

        guard case let .failure(refused) = await h.handle(.accountLoginSubmitCode(AccountLoginCodeParams(accountID: codexAccount.id, code: "abc"))) else {
            Issue.record("expected a refusal"); return
        }
        #expect(refused.code == .invalidRequest)
        // Claude's code still goes through.
        guard case .accepted = await h.handle(.accountLoginSubmitCode(AccountLoginCodeParams(accountID: claudeAccount.id, code: "abc"))) else {
            Issue.record("expected the code to go through"); return
        }
        #expect(try await r.f.fake.waitForStdin(count: 1) == ["abc"])

        guard case .accepted = await h.handle(.accountLoginCancel(AccountTarget(accountID: codexAccount.id))) else {
            Issue.record("expected the cancel to go through"); return
        }
        #expect(await !r.logins.isActive(codexAccount.id))
        #expect(await claudeLogins.isRunning(claudeAccount.id))
        guard case .accepted = await h.handle(.accountLoginCancel(AccountTarget(accountID: claudeAccount.id))) else {
            Issue.record("expected the cancel to go through"); return
        }
        #expect(await TerminalProbe.eventually { r.f.registry.live.isEmpty })
    }
}
