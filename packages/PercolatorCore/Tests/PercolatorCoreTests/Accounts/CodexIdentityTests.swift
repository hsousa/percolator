import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Who a Codex account is signed in as (`AccountService.refresh` → `AgentProvider.readIdentity` → `account/read` on a
/// short-lived app-server under the account's `CODEX_HOME`), the System Codex account's state, and the sign-in probe
/// routed by the account's provider. Claude's `claude auth status` never runs for a Codex account.
@Suite(.timeLimit(.minutes(1))) struct CodexIdentityTests {
    struct Rig {
        let f: ManagerFixture
        let codex: FakeCodex
        let runner: StubRunner
        let service: AccountService

        func expectEveryLaunchGone() {
            for index in codex.launchPIDs().indices { #expect(codex.launchHasExited(index), "launch \(index) still runs") }
        }
    }

    /// An `AccountService` whose Codex identity reader runs `fake` (nil binary: codex isn't found).
    private func rig(binary: Bool = true, codexIdentity: Bool = true, readsSystemStatus: Bool = true) async throws -> Rig {
        let f = try await ManagerFixture.make()
        let codex = try FakeCodex.make(in: f.temp.url)
        let runner = StubRunner(status: 0, stdout: #"{"loggedIn": true, "email": "claude@example.com"}"#)
        let executable = binary ? codex.executable : nil
        let environment = codex.environment.merging(["PATH": "/usr/bin:/bin", "HOME": f.temp.url.path]) { _, new in new }
        let service = AccountService(
            store: f.accounts, state: f.store, sessions: f.manager, logins: f.loginService(),
            identitySources: codexIdentity
                ? [.codex: AccountIdentitySource(provider: CodexProvider(), launch: { (executable, environment) })] : [:],
            runner: runner, binary: { URL(fileURLWithPath: "/opt/claude") }, environment: { ["PATH": "/usr/bin:/bin"] },
            systemProviders: [.claude, .codex], readsSystemStatus: readsSystemStatus, registry: f.registry, home: f.temp.url
        )
        return Rig(f: f, codex: codex, runner: runner, service: service)
    }

    private static func accountRead(_ result: String) throws -> [String] {
        try CodexRecorded.preamble() + [
            "#request \(CodexWire.accountRead)",
            CodexRecorded.answer(CodexWire.accountRead, try CodexAccountClientTests.object(result)),
        ]
    }

    static let signedInAnswer = #"{"account":{"type":"chatgpt","email":"ada@example.com","planType":"pro"},"requiresOpenaiAuth":true}"#
    static let signedOutAnswer = #"{"account":null,"requiresOpenaiAuth":true}"#

    @Test(.timeLimit(.minutes(1)))
    func aSignedInCodexAccountTakesItsEmailAndPlanAndClearsReauth() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        _ = try await r.f.accounts.update(work.id) { $0.needsReauth = true }
        try r.codex.enqueue(try Self.accountRead(Self.signedInAnswer))

        let refreshed = try await r.service.refresh(work.id)
        #expect(refreshed.email == "ada@example.com")
        #expect(refreshed.subscriptionType == "pro")
        #expect(refreshed.orgName == nil)
        #expect(!refreshed.needsReauth)
        #expect(await r.f.store.accounts.first { $0.id == work.id } == refreshed, "published")
        // Under the account's own CODEX_HOME, never Claude's status command.
        let directory = await r.f.accounts.credentialDirectory(work.id)
        #expect(r.codex.launchCodexHomes() == [directory.path])
        #expect(r.codex.launches() == [["app-server", "--listen", "stdio://"]])
        #expect(r.runner.calls.isEmpty)
        #expect(r.codex.sentMethods() == ["initialize", "initialized", CodexWire.accountRead])
        r.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSignedOutCodexAccountNeedsANewLoginAndKeepsWhoItWas() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        _ = try await r.f.accounts.update(work.id) { $0.email = "ada@example.com" }
        try r.codex.enqueue(try Self.accountRead(Self.signedOutAnswer))

        let refreshed = try await r.service.refresh(work.id)
        #expect(refreshed.needsReauth)
        #expect(refreshed.email == "ada@example.com", "still says who to sign in again")
        #expect(await r.f.store.accounts.first { $0.id == work.id }?.needsReauth == true)

        // Signing in again clears it.
        try r.codex.enqueue(try Self.accountRead(Self.signedInAnswer))
        #expect(try await r.service.refresh(work.id).needsReauth == false)
        r.expectEveryLaunchGone()
    }

    /// A slow read that started before a newer one signed the account in never flags it afterwards (a sign-in's refresh
    /// racing an older refresh).
    @Test(.timeLimit(.minutes(1)))
    func aStaleSignedOutReadNeverOverridesANewerSignIn() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try CodexRecorded.preamble() + [
            "#request \(CodexWire.accountRead)", "#waitfile go",
            CodexRecorded.answer(CodexWire.accountRead, try CodexAccountClientTests.object(Self.signedOutAnswer)),
        ])
        try r.codex.enqueue(try Self.accountRead(Self.signedInAnswer))
        let service = r.service
        let stale = Task { try await service.refresh(work.id) }
        #expect(try await r.codex.waitForStdinLine(containing: CodexWire.accountRead) != nil)
        let fresh = try await service.refresh(work.id)
        #expect(fresh.email == "ada@example.com" && !fresh.needsReauth)
        try r.codex.touch("go")
        _ = try await stale.value
        #expect(await r.f.accounts.account(work.id)?.needsReauth == false)
        #expect(await r.f.accounts.account(work.id)?.email == "ada@example.com")
        r.expectEveryLaunchGone()
    }

    /// A held read: `account/read` answered `answer` once file `gate` exists.
    private static func heldRead(_ answer: String, gate: String) throws -> [String] {
        try CodexRecorded.preamble() + [
            "#request \(CodexWire.accountRead)", "#waitfile \(gate)",
            CodexRecorded.answer(CodexWire.accountRead, try CodexAccountClientTests.object(answer)),
        ]
    }

    /// The other order: the older (signed-out) read lands first, then the newer signed-in one; the newer one wins.
    @Test(.timeLimit(.minutes(1)))
    func aNewerSignInWinsWhenTheOlderSignedOutReadLandsFirst() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try Self.heldRead(Self.signedOutAnswer, gate: "old"))
        try r.codex.enqueue(try Self.heldRead(Self.signedInAnswer, gate: "new"))
        let service = r.service
        let older = Task { try await service.refresh(work.id) }
        #expect(await TerminalProbe.eventually { r.codex.sentMethods().filter { $0 == CodexWire.accountRead }.count == 1 })
        let newer = Task { try await service.refresh(work.id) }
        #expect(await TerminalProbe.eventually { r.codex.sentMethods().filter { $0 == CodexWire.accountRead }.count == 2 })
        try r.codex.touch("old")
        _ = try await older.value
        try r.codex.touch("new")
        let final = try await newer.value
        #expect(!final.needsReauth && final.email == "ada@example.com")
        #expect(await r.f.accounts.account(work.id)?.needsReauth == false)
        r.expectEveryLaunchGone()
    }

    /// A remove refused (`accountInUse`) keeps the guard: a stale read still can't undo the newer one.
    @Test(.timeLimit(.minutes(1)))
    func aRefusedRemoveKeepsTheStaleReadGuard() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        let root = try await r.f.rootSession()
        try await r.f.store.updateSession(root.id) { $0.agents[0].accountID = work.id }
        try r.codex.enqueue(try Self.heldRead(Self.signedOutAnswer, gate: "old"))
        try r.codex.enqueue(try Self.accountRead(Self.signedInAnswer))
        let service = r.service
        let stale = Task { try await service.refresh(work.id) }
        #expect(await TerminalProbe.eventually { r.codex.sentMethods().filter { $0 == CodexWire.accountRead }.count == 1 })
        _ = try await service.refresh(work.id)
        await expectAccountError(.accountInUse) { try await service.remove(work.id, force: false) }
        try r.codex.touch("old")
        _ = try await stale.value
        #expect(await r.f.accounts.account(work.id)?.needsReauth == false)
    }

    /// Removal stops the account's sign-in before its directory goes: nothing (here Codex writing its home as the
    /// sign-in is cancelled) recreates it afterwards.
    @Test(.timeLimit(.minutes(1)))
    func removingAnAccountMidSignInLeavesItsDirectoryGone() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let logins = r.f.codexLoginService(r.codex)
        let service = AccountService(
            store: r.f.accounts, state: r.f.store, sessions: r.f.manager, logins: r.f.loginService(), providerLogins: [.codex: logins],
            runner: r.runner, binary: { URL(fileURLWithPath: "/opt/claude") }, registry: r.f.registry, home: r.f.temp.url
        )
        let work = try await service.create(label: "Work", provider: .codex)
        let directory = await r.f.accounts.credentialDirectory(work.id)
        try r.codex.enqueue(try CodexLoginScript.started() + [
            "#request \(CodexWire.accountLoginCancel)", "#mkhome sessions",
            CodexRecorded.answer(CodexWire.accountLoginCancel, .object(["status": .string("canceled")])), "#hang",
        ])
        _ = try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        try await service.remove(work.id, force: true)
        #expect(await TerminalProbe.eventually { r.codex.launchHasExited(0) })
        #expect(!FileManager.default.fileExists(atPath: directory.path), "recreated after removal")
        #expect(await r.f.accounts.account(work.id) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnreadableOrRefusedReadLeavesTheAccountAsItWas() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        let known = try await r.f.accounts.update(work.id) { $0.email = "ada@example.com"; $0.subscriptionType = "plus" }
        try r.codex.enqueue(try Self.accountRead(#"{"account":{"type":7}}"#))
        #expect(try await r.service.refresh(work.id) == known)
        try r.codex.enqueue(try CodexRecorded.preamble() + [
            "#request \(CodexWire.accountRead)", CodexRecorded.refusal(CodexWire.accountRead, "auth storage is locked"),
        ])
        #expect(try await r.service.refresh(work.id) == known)
        try r.codex.enqueue(try CodexRecorded.preamble() + ["#request \(CodexWire.accountRead)", "#exit 3"])
        #expect(try await r.service.refresh(work.id) == known)
        #expect(r.runner.calls.isEmpty)
        r.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodexThatCantStartOrIsMissingLeavesTheAccountAsItWas() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        let flagged = try await r.f.accounts.update(work.id) { $0.needsReauth = true }
        try r.codex.enqueue(["#request initialize", "#exit 3"])
        #expect(try await r.service.refresh(work.id) == flagged)

        let missing = try await rig(binary: false)
        defer { missing.f.temp.remove() }
        let other = try await missing.service.create(label: "Other", provider: .codex)
        #expect(try await missing.service.refresh(other.id) == other)
        #expect(missing.codex.launches().isEmpty)
        #expect(missing.runner.calls.isEmpty)

        // A provider without an identity reader: nothing runs, nothing changes.
        let unread = try await rig(codexIdentity: false)
        defer { unread.f.temp.remove() }
        let third = try await unread.service.create(label: "Third", provider: .codex)
        #expect(try await unread.service.refresh(third.id) == third)
        #expect(unread.codex.launches().isEmpty)
        #expect(unread.runner.calls.isEmpty, "never Claude's status command for a Codex account")
    }

    @Test(.timeLimit(.minutes(1)))
    func aClaudeAccountStillReadsClaudesStatus() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Claude work")
        let refreshed = try await r.service.refresh(work.id)
        #expect(refreshed.email == "claude@example.com")
        #expect(r.runner.calls.count == 1)
        #expect(r.codex.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSystemCodexAccountReadsItsOwnHome() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let systemID = Account.systemID(for: .codex)
        try r.codex.enqueue(try Self.accountRead(Self.signedInAnswer))
        let signedIn = try await r.service.refresh(systemID)
        #expect(signedIn.email == "ada@example.com")
        #expect(signedIn.subscriptionType == "pro")
        #expect(!signedIn.needsReauth)
        // ADR 0054: the Percolator-owned System home, never the person's own ~/.codex.
        let home = r.f.paths.accountsRoot.appending(path: "codex/default").standardizedFileURL.path
        #expect(r.codex.launchCodexHomes().map { $0.map { URL(fileURLWithPath: $0).standardizedFileURL.path } } == [home])

        try r.codex.enqueue(try Self.accountRead(Self.signedOutAnswer))
        let signedOut = try await r.service.refresh(systemID)
        #expect(signedOut.needsReauth)
        #expect(signedOut.email == nil)

        // Unreadable keeps what was known.
        try r.codex.enqueue(try Self.accountRead(#"{"account":5}"#))
        #expect(try await r.service.refresh(systemID) == signedOut)
        r.expectEveryLaunchGone()
    }

    /// Creating a Codex account runs nothing and seeds no Claude `config/`; the System accounts' read runs Claude only
    /// with no overlay (never under a Codex account's directory).
    @Test(.timeLimit(.minutes(1)))
    func creatingACodexAccountAndReadingSystemStatusNeverRunClaudeInItsDirectory() async throws {
        let r = try await rig(codexIdentity: false)
        defer { r.f.temp.remove() }
        let work = try await r.service.create(label: "Work", provider: .codex)
        let directory = await r.f.accounts.credentialDirectory(work.id)
        #expect(r.runner.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "config").path))
        await r.service.refreshSystemAccounts()
        #expect(r.runner.calls.count == 1, "Claude's System status only")
        let environment = r.runner.calls.first?.environment ?? [:]
        #expect(!environment.values.contains { $0.hasPrefix(directory.path) })
        // Claude's own System home (ADR 0054), never a Codex one.
        #expect(environment[AccountEnvironment.configVariable] == (await r.f.accounts.systemDirectory(.claude)).appending(path: "config").path)
        #expect(environment["CODEX_HOME"] == nil)
        #expect(r.codex.launches().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "config").path))
    }

    @Test(.timeLimit(.minutes(1)))
    func theSystemCodexAccountIsNotReadWhenStatusReadsAreOff() async throws {
        let r = try await rig(readsSystemStatus: false)
        defer { r.f.temp.remove() }
        let account = try await r.service.refresh(Account.systemID(for: .codex))
        #expect(account.email == nil)
        #expect(!account.needsReauth)
        #expect(r.codex.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSignedInCodexAccountIsProbedAsCodex() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let logins = r.f.codexLoginService(r.codex)
        let executable = r.codex.executable
        let environment = r.codex.environment.merging(["PATH": "/usr/bin:/bin", "HOME": r.f.temp.url.path]) { _, new in new }
        let signedIn = Mutex<[(AccountID, ProviderID)]>([])
        let service = AccountService(
            store: r.f.accounts, state: r.f.store, sessions: r.f.manager, logins: r.f.loginService(), providerLogins: [.codex: logins],
            identitySources: [.codex: AccountIdentitySource(provider: CodexProvider(), launch: { (executable, environment) })],
            runner: r.runner, binary: { URL(fileURLWithPath: "/opt/claude") }, environment: { ["PATH": "/usr/bin:/bin"] },
            onSignedIn: { id, provider in signedIn.withLock { $0.append((id, provider)) } }, registry: r.f.registry, home: r.f.temp.url
        )
        let work = try await service.create(label: "Work", provider: .codex)
        try r.codex.enqueue(try CodexLoginScript.started() + ["#waitfile done", CodexLoginScript.completed(success: true), "#hang"])
        // The refresh after the sign-in.
        try r.codex.enqueue(try Self.accountRead(Self.signedInAnswer))
        var events = r.f.hub.subscribe().makeAsyncIterator()
        _ = try await service.login(work.id, isNewAccount: true, connection: nil, loopback: true)
        try r.codex.touch("done")
        #expect(await events.eventsThroughLoginResult().last == .accountLoginResult(AccountLoginResult(accountID: work.id, ok: true)))
        #expect(await TerminalProbe.eventually { signedIn.withLock { $0.count } == 1 })
        #expect(signedIn.withLock { $0.first?.0 } == work.id)
        #expect(signedIn.withLock { $0.first?.1 } == .codex)
        #expect(await r.f.accounts.account(work.id)?.email == "ada@example.com", "refreshed through Codex before the result")
        #expect(r.runner.calls.isEmpty)
    }

    /// ADR 0054: System signs in fresh; success rereads System, reports ok and probes it as Codex.
    @Test(.timeLimit(.minutes(1)))
    func theSystemCodexAccountSignsInAndIsRefreshed() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let logins = r.f.codexLoginService(r.codex)
        let executable = r.codex.executable
        let environment = r.codex.environment.merging(["PATH": "/usr/bin:/bin", "HOME": r.f.temp.url.path]) { _, new in new }
        let signedIn = Mutex<[(AccountID, ProviderID)]>([])
        let service = AccountService(
            store: r.f.accounts, state: r.f.store, sessions: r.f.manager, logins: r.f.loginService(), providerLogins: [.codex: logins],
            identitySources: [.codex: AccountIdentitySource(provider: CodexProvider(), launch: { (executable, environment) })],
            runner: r.runner, binary: { URL(fileURLWithPath: "/opt/claude") }, environment: { ["PATH": "/usr/bin:/bin"] },
            onSignedIn: { id, provider in signedIn.withLock { $0.append((id, provider)) } },
            systemProviders: [.codex], registry: r.f.registry, home: r.f.temp.url
        )
        let systemID = Account.systemID(for: .codex)
        try r.codex.enqueue(try CodexLoginScript.started() + ["#waitfile done", CodexLoginScript.completed(success: true), "#hang"])
        try r.codex.enqueue(try Self.accountRead(Self.signedInAnswer))
        var events = r.f.hub.subscribe().makeAsyncIterator()
        _ = try await service.login(systemID, isNewAccount: false, connection: nil, loopback: true)
        try r.codex.touch("done")
        #expect(await events.eventsThroughLoginResult().last == .accountLoginResult(AccountLoginResult(accountID: systemID, ok: true)))
        #expect(await TerminalProbe.eventually { signedIn.withLock { $0.count } == 1 })
        #expect(signedIn.withLock { $0.first?.0 } == systemID)
        #expect(signedIn.withLock { $0.first?.1 } == .codex)
        #expect(await r.f.store.accounts.first { $0.id == systemID }?.email == "ada@example.com")
        #expect(r.runner.calls.isEmpty)
    }
}
