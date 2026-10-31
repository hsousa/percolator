import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

extension ManagerFixture {
    /// Browser sign-ins for this fixture's accounts: the fake `claude` in the temp dir, on the fixture's private registry.
    /// `binary` replaces the fake as the resolver.
    func loginService(
        urlTimeout: Duration = .seconds(10), lifetime: Duration = AccountLoginService.lifetime,
        binary: AccountLoginService.BinaryResolver? = nil
    ) -> AccountLoginService {
        let executable = fake.executable
        let resolver: AccountLoginService.BinaryResolver = binary ?? { executable }
        let environment = fake.environment.merging(["PATH": "/usr/bin:/bin", "HOME": temp.url.path]) { _, new in new }
        return AccountLoginService(
            store: accounts, binary: resolver, environment: { environment }, directory: temp.url, registry: registry,
            urlTimeout: urlTimeout, lifetime: lifetime, killGrace: .milliseconds(500), pollInterval: .milliseconds(20)
        )
    }

    /// An `AccountService` over this fixture. `runner` answers `claude auth status`; by default it fails, so a refresh
    /// falls back to the (absent) config file and leaves the account as it is.
    func accountService(
        runner: any CommandRunning = StubRunner(status: 1, stdout: ""), logins: AccountLoginService? = nil,
        onSignedIn: (@Sendable (AccountID) async -> Void)? = nil
    ) -> AccountService {
        AccountService(
            store: accounts, state: store, sessions: manager, logins: logins ?? loginService(), runner: runner,
            binary: { URL(fileURLWithPath: "/opt/claude") }, environment: { ["PATH": "/usr/bin:/bin"] }, onSignedIn: onSignedIn
        )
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
            _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: name, workspace: .root, accountID: work.id)).session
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
        let pinned = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "work", workspace: .root, accountID: work.id)).session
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

    @Test func refreshReturnsTheStoredAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        #expect(try await service.refresh(work.id) == work)
        await expectAccountError(.notFound) { try await service.refresh("ghost") }
    }

    /// Default is the person's own login, read by no one here: asking to refresh it is a bad request, not a missing account.
    @Test func refreshingDefaultIsAnInvalidRequest() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        do {
            _ = try await f.accountService().refresh(Account.defaultID)
            Issue.record("expected invalidRequest")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
            #expect(error.message.contains("Default"))
        }
    }
}
