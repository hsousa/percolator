import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

extension ManagerFixture {
    /// An `AccountService` over this fixture whose login terminals run `binary` (the fake shell unless given).
    func accountService(binary: URL? = nil) -> AccountService {
        let executable = binary ?? shell.executable
        return AccountService(
            store: accounts, state: store, terminals: terminals, sessions: manager, runner: ProcessRunner(),
            binary: { executable }, hostID: ManagerFixture.host
        )
    }
}

/// Feeds a terminal attachment (replay, then live bytes) into a `TerminalProbe`.
final class LoginWatch: Sendable {
    let probe = TerminalProbe()
    private let task: Mutex<Task<Void, Never>?> = Mutex(nil)

    init(_ attachment: TerminalAttachment) {
        probe.sink(attachment.replay)
        let probe = probe, subscriber = attachment.subscriber
        let task = Task {
            await subscriber.drain { delivery in
                if case let .bytes(_, data) = delivery { probe.sink(data) }
            }
            probe.finish()
        }
        self.task.withLock { $0 = task }
    }
}

@Suite struct AccountServiceTests {
    /// The next `accounts` event, skipping everything else.
    private func nextAccounts(_ events: inout AsyncStream<SequencedEvent>.Iterator) async -> [Account]? {
        while let event = await events.next() {
            if case let .accountsUpdated(accounts) = event.event { return accounts }
        }
        return nil
    }

    @Test func createRenameAndRemovePublishTheAccounts() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        var events = f.hub.subscribe().makeAsyncIterator()

        let work = try await service.create(label: "Work")
        #expect(await nextAccounts(&events) == [work])
        #expect(await f.store.accounts == [work])
        #expect(await service.list() == [work])

        let renamed = try await service.rename(work.id, label: "Job")
        #expect(renamed.label == "Job")
        #expect(await nextAccounts(&events) == [renamed])

        try await service.remove(work.id, force: false)
        #expect(await nextAccounts(&events) == [])
        #expect(await service.list().isEmpty)
    }

    @Test func removeRefusesWhileSessionsPinTheAccountUnlessForced() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        let project = try await f.manager.addProject(path: f.repo.path)
        for name in ["a", "b", "c"] {
            _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: name, workspace: .root, accountID: work.id))
        }
        // An archived session doesn't count.
        let archived = try #require(await f.store.sessions(in: project.id).first { $0.name == "c" })
        _ = try await f.store.updateSession(archived.id) { $0.status = .archived }

        do {
            try await service.remove(work.id, force: false)
            Issue.record("expected a refusal")
        } catch let error as ProtocolError {
            #expect(error.code == .accountInUse)
            #expect(error.message == "2 sessions use this account")
        }
        #expect(await service.list() == [work])

        try await service.remove(work.id, force: true)
        #expect(await service.list().isEmpty)
        // The pins dangle; nothing else is cleared.
        #expect(await f.store.sessions(in: project.id).allSatisfy { $0.accountID == work.id })
    }

    @Test func removeClearsProjectsDefaultingToTheAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        let other = try await service.create(label: "Other")
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await service.remove(other.id, force: false)
        #expect(await f.store.project(project.id)?.defaultAccountID == work.id)
        try await service.remove(work.id, force: false)
        #expect(await f.store.project(project.id)?.defaultAccountID == nil)
        // Published like any other project change.
        var cleared: Project?
        while cleared == nil, let event = await events.next() {
            if case let .projectUpserted(project) = event.event { cleared = project }
        }
        #expect(cleared?.defaultAccountID == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aForcedRemoveStopsTheAgentsOfPinnedSessions() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        let project = try await f.manager.addProject(path: f.repo.path)
        let pinned = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "work", workspace: .root, accountID: work.id))
        let agent = pinned.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        _ = await events.statuses(of: pinned.id, from: .idle, until: .running)
        #expect(await f.agents.isProcessRunning(agent))

        try await service.remove(work.id, force: true)
        #expect(await !f.agents.isProcessRunning(agent))
        // Stopped, not archived; the pin dangles.
        let after = try #require(await f.store.session(pinned.id))
        #expect(after.status != .archived)
        #expect(after.accountID == work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func removeClosesTheAccountsLoginTerminals() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        let other = try await service.create(label: "Other")
        let login = try await service.loginTerminal(work.id, cols: 80, rows: 24)
        let kept = try await service.loginTerminal(other.id, cols: 80, rows: 24)

        try await service.remove(work.id, force: false)
        await expectAccountError(.notFound) { try await f.terminals.attach(login.id) }
        _ = try await f.terminals.attach(kept.id)
        try await f.manager.closeTerminal(kept.id)
    }

    @Test func refreshReturnsTheStoredAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        #expect(try await service.refresh(work.id) == work)
        await expectAccountError(.notFound) { try await service.refresh("ghost") }
    }

    @Test(.timeLimit(.minutes(1)))
    func theLoginTerminalRunsClaudeUnderTheAccountAndBelongsToNoSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        let session = try await f.rootSession()

        let info = try await service.loginTerminal(work.id, cols: 100, rows: 30)
        #expect(info.state == .running)
        #expect(info.command == ClaudeLaunch.quote(f.shell.executable.path))
        #expect(info.agentID == nil)

        let watch = LoginWatch(try await f.terminals.attach(info.id))
        await watch.probe.waitFor("READY")
        // Spawned directly with no arguments; its environment carries the account.
        _ = await f.terminals.write(Data("env \(AccountEnvironment.configVariable)\n".utf8), to: info.id)
        await watch.probe.waitFor(await f.accounts.configDirectory(work.id).path)
        _ = await f.terminals.write(Data("env \(AccountEnvironment.credentialVariable)\n".utf8), to: info.id)
        await watch.probe.waitFor(await f.accounts.credentialDirectory(work.id).path)
        _ = await f.terminals.write(Data("env TERM_PROGRAM\n".utf8), to: info.id)
        await watch.probe.waitFor("Percolator")

        // Not part of any session, so never in a snapshot, never persisted and never restored.
        #expect(await f.store.session(containingTerminal: info.id) == nil)
        #expect(await f.store.snapshot.sessions.allSatisfy { $0.terminals.isEmpty })
        #expect(await f.store.session(session.id)?.terminals.isEmpty == true)

        try await f.manager.closeTerminal(info.id)
        await expectAccountError(.notFound) { try await f.terminals.attach(info.id) }
    }

    @Test func theLoginTerminalNeedsAKnownAccountAndClaude() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await expectAccountError(.accountUnavailable) { try await f.accountService().loginTerminal("ghost", cols: 80, rows: 24) }

        let work = try await f.accounts.create(label: "Work")
        let missing = AccountService(
            store: f.accounts, state: f.store, terminals: f.terminals, sessions: f.manager, runner: ProcessRunner(),
            binary: { nil }, hostID: ManagerFixture.host
        )
        await expectAccountError(.launchFailed) { try await missing.loginTerminal(work.id, cols: 80, rows: 24) }
    }
}
