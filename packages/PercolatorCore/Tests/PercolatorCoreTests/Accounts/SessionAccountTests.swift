import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

func expectAccountError(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> some Any) async {
    do {
        _ = try await body()
        Issue.record("expected \(code)", sourceLocation: sourceLocation)
    } catch let error as ProtocolError {
        #expect(error.code == code, sourceLocation: sourceLocation)
    } catch {
        Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
    }
}

@Suite(.timeLimit(.minutes(1))) struct SessionAccountTests {
    private func project(_ f: ManagerFixture) async throws -> Project {
        try await f.manager.addProject(path: f.repo.path)
    }

    private func create(_ f: ManagerFixture, in project: Project, name: String = "main", account: AccountID? = nil) async throws -> Session {
        try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: name, workspace: .root, accountID: account)).session
    }

    @Test func theProjectDefaultSeedsANewSessionsAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let project = try await project(f)
        let updated = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))
        #expect(updated.defaultAccountID == work.id)

        let session = try await create(f, in: project)
        #expect(session.agents[0].accountID == work.id)
        #expect(await f.store.session(session.id)?.agents[0].accountID == work.id)
    }

    @Test func anExplicitAccountOverridesTheProjectDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let home = try await f.accounts.create(label: "Home")
        let project = try await project(f)
        _ = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))

        #expect(try await create(f, in: project, name: "a", account: home.id).agents[0].accountID == home.id)
        // "default" is the person's own login: stored as no pin, not as the project's default.
        #expect(try await create(f, in: project, name: "b", account: Account.defaultID).agents[0].accountID == nil)
    }

    @Test func withNoDefaultsASessionHasNoPin() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        #expect(try await f.rootSession().agents[0].accountID == nil)
    }

    @Test func anUnknownAccountIsUnavailable() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        await expectAccountError(.accountUnavailable) { try await create(f, in: project, account: "ghost") }
        #expect(await f.allSessions().isEmpty)
        await expectAccountError(.accountUnavailable) {
            try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: "ghost"))
        }
        let session = try await create(f, in: project)
        await expectAccountError(.accountUnavailable) {
            try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: "ghost"))
        }
    }

    @Test func theAccountCanChangeUntilTheFirstPrompt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let session = try await f.rootSession()

        let pinned = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: work.id))
        #expect(pinned.agents[0].accountID == work.id)
        let back = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: Account.defaultID))
        #expect(back.agents[0].accountID == nil)
        _ = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: work.id))

        // A conversation exists: Claude has it under this account's login, so the pin is fixed.
        _ = try await f.store.updateSession(session.id) { $0.agents[0].conversationID = UUID().uuidString.lowercased() }
        await expectAccountError(.accountLocked) {
            try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: nil))
        }
        #expect(await f.store.session(session.id)?.agents[0].accountID == work.id)
    }

    /// A first prompt that never launches Claude records no conversation, so the pin stays changeable.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aFirstPromptThatFailsToLaunchLeavesThePinUnlocked(spawnFails: Bool) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let binary: String
        if spawnFails {
            // Found and executable, but not something the kernel can run: the spawn itself fails.
            let bogus = f.temp.url.appending(path: "not-claude")
            try FakeExecutable.install(Data([0, 1, 2, 3]), at: bogus)
            binary = bogus.path
        } else {
            binary = "/nonexistent/claude"
        }
        let work = try await f.accounts.create(label: "Work")
        let session = try await f.rootSession()
        _ = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: work.id))
        // After the create, which refuses a provider that can't run.
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: binary)

        await expectAccountError(.launchFailed) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        #expect(await f.store.session(session.id)?.agents[0].conversationID == nil)
        let repinned = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: nil))
        #expect(repinned.agents[0].accountID == nil)
    }

    /// Claude starts but exits before the prompt is written (the runner's flush of `.turnStarted` is held until it
    /// has): the prompt fails, and with no transcript the fresh id is cleared, so the pin stays changeable. With a
    /// transcript (Claude recorded the conversation before dying) the id is kept and the pin locked.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func claudeExitingBeforeThePromptIsWritten(transcriptWritten: Bool) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let session = try await f.rootSession()
        _ = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: work.id))
        let agent = session.agents[0].id
        try f.fake.enqueue(["#exit 1"])
        let agents = f.agents, store = f.store, fixture = f
        await f.agents.setBeforeRecordForTesting { update in
            guard update == .turnStarted else { return }
            if transcriptWritten, let id = await store.session(session.id)?.agents[0].conversationID {
                let transcript = fixture.transcriptURL(for: id)
                try? FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data().write(to: transcript)
            }
            _ = await waitFor { await !agents.isProcessRunning(agent) }
        }

        await expectAccountError(.launchFailed) {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        }
        let stored = await f.store.session(session.id)?.agents[0].conversationID
        if transcriptWritten {
            #expect(stored != nil)
            await expectAccountError(.accountLocked) {
                try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: nil))
            }
        } else {
            #expect(stored == nil)
            #expect(try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: nil)).agents[0].accountID == nil)
        }
        await f.agents.setBeforeRecordForTesting(nil)
    }

    /// A conversation that already exists keeps its id through a failed launch, so the next prompt still resumes it.
    @Test(.timeLimit(.minutes(1)))
    func aFailedLaunchKeepsAStoredConversation() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // After the create, which refuses a provider that can't run.
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        let stored = UUID().uuidString.lowercased()
        _ = try await f.store.updateSession(session.id) { $0.agents[0].conversationID = stored }

        await expectAccountError(.launchFailed) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        #expect(await f.store.session(session.id)?.agents[0].conversationID == stored)
    }

    @Test func settingTheAccountOfAnUnknownSessionIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await expectAccountError(.notFound) {
            try await f.manager.setSessionAccount(SetAccountParams(sessionID: SessionID(host: ManagerFixture.host, local: "nope"), accountID: nil))
        }
        await expectAccountError(.notFound) {
            try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: ProjectID(host: ManagerFixture.host, local: "nope"), accountID: nil))
        }
    }

    @Test func theProjectDefaultPersists() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let project = try await project(f)
        _ = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.project(project.id)?.defaultAccountID == work.id)

        // "default" is an explicit Default (#142), stored as such; nil inherits the global default.
        let explicit = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: Account.defaultID))
        #expect(explicit.defaultAccountID == Account.defaultID)
        let cleared = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: nil))
        #expect(cleared.defaultAccountID == nil)
    }
}
