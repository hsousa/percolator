import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

extension AsyncStream<SequencedEvent>.Iterator {
    /// The events before the `account.loginNeedsCode` for `sentinel`, which the test publishes to mark where to stop.
    mutating func events(until sentinel: AccountID) async -> [Event] {
        var events: [Event] = []
        while let next = await self.next() {
            if next.event == .accountLoginNeedsCode(AccountTarget(accountID: sentinel)) { return events }
            events.append(next.event)
        }
        return events
    }

    /// The events up to and including the first `account.loginResult`.
    mutating func eventsThroughLoginResult() async -> [Event] {
        var events: [Event] = []
        while let next = await self.next() {
            events.append(next.event)
            if case .accountLoginResult = next.event { return events }
        }
        return events
    }
}

/// Answers `claude auth status` once `gate` opens, signed in as `stdout` says; records that it returned.
final class GatedRunner: CommandRunning {
    let gate: Gate
    let stdout: String
    private let finished = Mutex(false)
    var returned: Bool { finished.withLock { $0 } }

    init(gate: Gate, stdout: String) {
        self.gate = gate
        self.stdout = stdout
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        await gate.wait()
        defer { finished.withLock { $0 = true } }
        return CommandResult(status: 0, stdout: stdout, stderr: "")
    }
}

@Suite(.timeLimit(.minutes(1))) struct AccountLoginFlowTests {
    private static let signedIn = #"{"loggedIn": true, "email": "grace@example.com"}"#
    private static let sentinel: AccountID = "sentinel"

    private func markEnd(_ f: ManagerFixture) async {
        await f.store.publishNotice(.accountLoginNeedsCode(AccountTarget(accountID: Self.sentinel)))
    }

    @Test func noticesAreSequencedButLeaveTheSnapshotAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let before = await f.store.welcomeState()
        var events = f.hub.subscribe().makeAsyncIterator()
        await f.store.publishNotice(.accountLoginResult(AccountLoginResult(accountID: "work", ok: true)))
        #expect(await events.next() == SequencedEvent(seq: before.seq + 1, event: .accountLoginResult(AccountLoginResult(accountID: "work", ok: true))))
        #expect(await f.store.snapshot == before.snapshot)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSuccessfulLoginRefreshesTheAccountThenReportsOk() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService(runner: StubRunner(status: 0, stdout: Self.signedIn))
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        var events = f.hub.subscribe().makeAsyncIterator()

        #expect(try await service.login(work.id, isNewAccount: true, connection: nil, loopback: true) == FakeLine.loginURL)
        try f.fake.touch("done")
        let seen = await events.eventsThroughLoginResult()
        let refreshed = try #require(await f.accounts.account(work.id))
        #expect(refreshed.email == "grace@example.com")
        #expect(seen == [.accountsUpdated([refreshed]), .accountLoginResult(AccountLoginResult(accountID: work.id, ok: true))])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSuccessfulLoginAsksForAProbeOfThatAccountAndAFailedOneDoesNot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let probed = Mutex<[String]>([])
        let service = f.accountService(onSignedIn: { id, provider in probed.withLock { $0.append("\(id) \(provider.rawValue)") } })
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        try f.fake.touch("done")
        _ = await events.eventsThroughLoginResult()
        #expect(await TerminalProbe.eventually { probed.withLock { $0 } == ["\(work.id) claude"] })

        let home = try await service.create(label: "Home")
        try f.fake.enqueue(FakeLine.loginOpening + ["#exit 1"])
        _ = try? await service.login(home.id, isNewAccount: false, connection: nil, loopback: true)
        _ = await events.eventsThroughLoginResult()
        #expect(probed.withLock { $0 } == ["\(work.id) claude"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoginWhoseRefreshFindsNoIdentityStillReportsOk() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        try f.fake.touch("done")
        #expect(await events.eventsThroughLoginResult() == [.accountLoginResult(AccountLoginResult(accountID: work.id, ok: true))])
        #expect(await f.accounts.account(work.id) == work)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedLoginOfANewAccountRemovesItThenReportsTheError() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#stderr Error: the code was invalid", "#exit 1"])
        var events = f.hub.subscribe().makeAsyncIterator()

        _ = try await service.login(work.id, isNewAccount: true, connection: nil, loopback: true)
        try f.fake.touch("done")
        let error = "Opening your browser to sign in...\nError: the code was invalid"
        #expect(await events.eventsThroughLoginResult() == [
            .accountsUpdated([]), .accountLoginResult(AccountLoginResult(accountID: work.id, ok: false, error: error)),
        ])
        #expect(await f.accounts.account(work.id) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedReloginKeepsTheAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        try f.fake.enqueue([FakeLine.loginURL, "#waitfile done", "#exit 1"])
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        try f.fake.touch("done")
        #expect(await events.eventsThroughLoginResult() == [
            .accountLoginResult(AccountLoginResult(accountID: work.id, ok: false, error: "Login failed (exit status 1).")),
        ])
        #expect(await f.accounts.account(work.id) == work)
    }

    /// `isNewAccount` from a confused client never removes an account that has signed in or that a session uses.
    @Test(.timeLimit(.minutes(1)))
    func isNewAccountNeverRemovesAnAccountInUse() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let signedIn = try await service.create(label: "Work")
        _ = try await f.accounts.update(signedIn.id) { $0.email = "ada@example.com" }
        let pinned = try await service.create(label: "Home")
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "s", workspace: .root, accountID: pinned.id)).session

        for id in [signedIn.id, pinned.id] {
            try f.fake.enqueue([FakeLine.loginURL, "#waitfile \(id)", "#exit 1"])
            var events = f.hub.subscribe().makeAsyncIterator()
            _ = try await service.login(id, isNewAccount: true, connection: nil, loopback: true)
            try f.fake.touch(id)
            _ = await events.eventsThroughLoginResult()
            #expect(await f.accounts.account(id) != nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingPublishesNoResultAndRemovesOnlyANewAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        let home = try await service.create(label: "Home")
        var events = f.hub.subscribe().makeAsyncIterator()

        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await service.login(work.id, isNewAccount: true, connection: nil, loopback: true)
        await service.cancelLogin(work.id)
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await service.login(home.id, isNewAccount: false, connection: nil, loopback: true)
        await service.cancelLogin(home.id)
        await markEnd(f)

        #expect(await events.events(until: Self.sentinel) == [.accountsUpdated([home])])
        #expect(await f.accounts.account(work.id) == nil)
        #expect(await f.accounts.account(home.id) == home)
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func theConnectionEndingRemovesANewAccountButNotAReloginsAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let logins = f.loginService()
        let service = f.accountService(logins: logins)
        let work = try await service.create(label: "Work")
        let home = try await service.create(label: "Home")
        let connection = UUID()
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await service.login(work.id, isNewAccount: true, connection: connection, loopback: true)
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await service.login(home.id, isNewAccount: false, connection: connection, loopback: true)

        await service.connectionEnded(connection)
        #expect(await f.accounts.account(work.id) == nil)
        #expect(await !logins.isRunning(work.id))
        // A re-login isn't tied to its connection: the browser may still finish it.
        #expect(await logins.isRunning(home.id))
        await service.cancelLogin(home.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func thePastePromptPublishesNeedsCodeAndTheCodeGoesThrough() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#partial Paste code here if prompted > ", "#await", "#exit 0"])
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true)

        #expect(await events.next()?.event == .accountLoginNeedsCode(AccountTarget(accountID: work.id)))
        try await service.submitLoginCode(work.id, code: "abc")
        #expect(try await f.fake.waitForStdin(count: 1) == ["abc"])
        #expect(await events.eventsThroughLoginResult() == [.accountLoginResult(AccountLoginResult(accountID: work.id, ok: true))])
    }

    @Test(.timeLimit(.minutes(1)))
    func aStartFailureRemovesANewAccountAndPublishesNoResult() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(["#stderr Error: unknown option '--claudeai'", "#exit 2"])
        var events = f.hub.subscribe().makeAsyncIterator()
        await expectAccountError(.launchFailed) { try await service.login(work.id, isNewAccount: true, connection: nil, loopback: true) }
        await markEnd(f)
        #expect(await events.events(until: Self.sentinel) == [.accountsUpdated([])])
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAnAccountKillsItsLoginWithoutAResult() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let logins = f.loginService()
        let service = f.accountService(logins: logins)
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        var events = f.hub.subscribe().makeAsyncIterator()

        try await service.remove(work.id, force: false)
        await markEnd(f)
        #expect(await events.events(until: Self.sentinel) == [.accountsUpdated([])])
        #expect(await !logins.isRunning(work.id))
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    /// System signs in (ADR 0054), but only through a provider with a sign-in runner.
    @Test func unrunnableSystemAndUnknownAccountsAreRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        await expectAccountError(.invalidRequest) { try await service.login("default:gemini", isNewAccount: false, connection: nil, loopback: true) }
        await expectAccountError(.accountUnavailable) { try await service.login("ghost", isNewAccount: true, connection: nil, loopback: true) }
        await expectAccountError(.invalidRequest) { try await service.submitLoginCode("ghost", code: "abc") }
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownKillsLoginsAndKeepsNewAccounts() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        let connection = UUID()
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await service.login(work.id, isNewAccount: true, connection: connection, loopback: true)
        var events = f.hub.subscribe().makeAsyncIterator()

        await service.beginShutdown()
        await service.connectionEnded(connection)
        await service.shutdown()
        await markEnd(f)
        #expect(await events.events(until: Self.sentinel).isEmpty)
        #expect(await f.accounts.account(work.id) != nil)
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    /// `login`'s result, which must be the error `end` maps to.
    private func expectInterruption(
        _ login: Task<String, any Error>, _ end: AccountLoginService.End, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        do {
            _ = try await login.value
            Issue.record("expected an interruption", sourceLocation: sourceLocation)
        } catch let error as ProtocolError {
            #expect(error == end.interruption, sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
        }
    }

    /// An account service whose sign-ins resolve `claude` only once `gate` opens.
    private func heldService(_ f: ManagerFixture, gate: Gate) -> AccountService {
        let executable = f.fake.executable
        return f.accountService(logins: f.loginService(binary: {
            await gate.wait()
            return executable
        }))
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingBeforeTheLinkRemovesANewAccountWithoutAResult() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        // Never prints a link.
        try f.fake.enqueue(["#waitfile never"])
        var events = f.hub.subscribe().makeAsyncIterator()

        let login = Task { try await service.login(work.id, isNewAccount: true, connection: nil, loopback: true) }
        #expect(await TerminalProbe.eventually { f.registry.live.count == 1 })
        await service.cancelLogin(work.id)
        await expectInterruption(login, .cancelled)
        await markEnd(f)
        #expect(await events.events(until: Self.sentinel) == [.accountsUpdated([])])
        #expect(await f.accounts.account(work.id) == nil)
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func theConnectionEndingWhileTheLoginResolvesRemovesANewAccountWithoutAResult() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let gate = Gate()
        let service = heldService(f, gate: gate)
        let work = try await service.create(label: "Work")
        let connection = UUID()
        var events = f.hub.subscribe().makeAsyncIterator()

        let login = Task { try await service.login(work.id, isNewAccount: true, connection: connection, loopback: true) }
        #expect(await TerminalProbe.eventually { gate.entered == 1 })
        await service.connectionEnded(connection)
        gate.open()
        await expectInterruption(login, .connectionLost)
        await markEnd(f)
        #expect(await events.events(until: Self.sentinel) == [.accountsUpdated([])])
        #expect(await f.accounts.account(work.id) == nil)
        #expect(f.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplacedLoginKeepsTheNewAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let gate = Gate()
        let service = heldService(f, gate: gate)
        let work = try await service.create(label: "Work")

        let first = Task { try await service.login(work.id, isNewAccount: true, connection: nil, loopback: true) }
        #expect(await TerminalProbe.eventually { gate.entered == 1 })
        let second = Task { try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true) }
        #expect(await TerminalProbe.eventually { gate.entered == 2 })
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        gate.open()
        await expectInterruption(first, .replaced)
        #expect(try await second.value == FakeLine.loginURL)
        #expect(await f.accounts.account(work.id) == work)
        await service.cancelLogin(work.id)
        #expect(await f.accounts.account(work.id) == work)
    }

    /// Whether the account may go is checked again when the sign-in ends: a session pinned it meanwhile.
    @Test(.timeLimit(.minutes(1)))
    func aNewAccountPinnedDuringItsLoginSurvivesTheFailure() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 1"])
        _ = try await service.login(work.id, isNewAccount: true, connection: nil, loopback: true)
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "s", workspace: .root, accountID: work.id)).session
        var events = f.hub.subscribe().makeAsyncIterator()

        try f.fake.touch("done")
        let seen = await events.eventsThroughLoginResult()
        #expect(seen.last == .accountLoginResult(AccountLoginResult(accountID: work.id, ok: false, error: "Opening your browser to sign in...")))
        #expect(!seen.contains(.accountsUpdated([])))
        #expect(await f.accounts.account(work.id) == work)
    }

    /// A start that can't launch leaves the account's running sign-in alone, and with it the account.
    @Test(.timeLimit(.minutes(1)))
    func aLaunchFailureKeepsANewAccountWhoseOlderLoginRuns() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let broken = f.temp.url.appending(path: "not-executable")
        try Data("#!/bin/sh\n".utf8).write(to: broken)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: broken.path)
        let binary = Mutex(f.fake.executable)
        let logins = f.loginService(binary: { binary.withLock { $0 } })
        let service = f.accountService(logins: logins)
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true)

        binary.withLock { $0 = broken }
        await expectAccountError(.launchFailed) { try await service.login(work.id, isNewAccount: true, connection: nil, loopback: true) }
        #expect(await f.accounts.account(work.id) == work)
        #expect(await logins.isRunning(work.id))
        await service.cancelLogin(work.id)
    }

    /// An account removed while its successful sign-in refreshes it gets no `loginResult`.
    @Test(.timeLimit(.minutes(1)))
    func anAccountRemovedDuringTheRefreshGetsNoResult() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let gate = Gate()
        let runner = GatedRunner(gate: gate, stdout: Self.signedIn)
        let service = f.accountService(runner: runner)
        let work = try await service.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        var events = f.hub.subscribe().makeAsyncIterator()

        try f.fake.touch("done")
        #expect(await TerminalProbe.eventually { gate.entered == 1 })
        try await service.remove(work.id, force: false)
        gate.open()
        #expect(await TerminalProbe.eventually { runner.returned })
        // The rest of the sign-in's end is a few actor hops; give them a moment's worth of round trips.
        for _ in 0 ..< 20 { _ = await f.accounts.account(work.id); _ = await service.list() }
        await markEnd(f)
        #expect(await events.events(until: Self.sentinel) == [.accountsUpdated([])])
    }

}
