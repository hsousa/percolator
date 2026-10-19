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

@Suite struct SessionAccountTests {
    private func project(_ f: ManagerFixture) async throws -> Project {
        try await f.manager.addProject(path: f.repo.path)
    }

    private func create(_ f: ManagerFixture, in project: Project, name: String = "main", account: AccountID? = nil) async throws -> Session {
        try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: name, workspace: .root, accountID: account))
    }

    @Test func theProjectDefaultSeedsANewSessionsAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let project = try await project(f)
        let updated = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))
        #expect(updated.defaultAccountID == work.id)

        let session = try await create(f, in: project)
        #expect(session.accountID == work.id)
        #expect(await f.store.session(session.id)?.accountID == work.id)
    }

    @Test func anExplicitAccountOverridesTheProjectDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let home = try await f.accounts.create(label: "Home")
        let project = try await project(f)
        _ = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))

        #expect(try await create(f, in: project, name: "a", account: home.id).accountID == home.id)
        // "default" is the person's own login: stored as no pin, not as the project's default.
        #expect(try await create(f, in: project, name: "b", account: Account.defaultID).accountID == nil)
    }

    @Test func withNoDefaultsASessionHasNoPin() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        #expect(try await f.rootSession().accountID == nil)
    }

    @Test func anUnknownAccountIsUnavailable() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        await expectAccountError(.accountUnavailable) { try await create(f, in: project, account: "ghost") }
        #expect(await f.store.sessions(in: project.id).isEmpty)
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
        #expect(pinned.accountID == work.id)
        let back = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: Account.defaultID))
        #expect(back.accountID == nil)
        _ = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: work.id))

        // A conversation exists: Claude has it under this account's login, so the pin is fixed.
        _ = try await f.store.updateSession(session.id) { $0.agents[0].claudeSessionID = UUID().uuidString.lowercased() }
        await expectAccountError(.accountLocked) {
            try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: nil))
        }
        #expect(await f.store.session(session.id)?.accountID == work.id)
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

        let cleared = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: Account.defaultID))
        #expect(cleared.defaultAccountID == nil)
    }
}
