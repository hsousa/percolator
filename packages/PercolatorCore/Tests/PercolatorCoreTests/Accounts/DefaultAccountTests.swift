import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The host-wide default account (#142): `AccountStore` keeps it, `StateStore` mirrors and publishes it, `createSession`
/// resolves request > project > global, and `account.setDefault` routes from local and paired remote connections.
@Suite(.timeLimit(.minutes(1))) struct DefaultAccountTests {
    private func freshStore(_ f: ManagerFixture) async throws -> AccountStore {
        let store = AccountStore(
            root: f.paths.accountsRoot, sharedClaudeDirectory: f.claudeHome, sharedClaudeJSON: f.temp.url.appending(path: "claude.json"), sharedCodexDirectory: f.temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        try await store.load()
        return store
    }

    private func project(_ f: ManagerFixture) async throws -> Project {
        try await f.manager.addProject(path: f.repo.path)
    }

    private func create(_ f: ManagerFixture, in project: Project, name: String, account: AccountID? = nil) async throws -> Session {
        try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: name, workspace: .root, accountID: account)).session
    }

    private func setProjectDefault(_ f: ManagerFixture, _ project: Project, _ id: AccountID?) async throws {
        _ = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: id))
    }

    /// The next `accounts.default` event, skipping everything else.
    private func nextDefault(_ events: inout AsyncStream<SequencedEvent>.Iterator) async -> DefaultAccount? {
        while let event = await events.next() {
            if case let .accountsDefault(value) = event.event { return value }
        }
        return nil
    }

    // MARK: AccountStore

    @Test func aFileWithoutTheKeyLoadsDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        // `create` wrote the file without a default.
        let data = try Data(contentsOf: f.paths.accountsRoot.appending(path: "accounts.json"))
        #expect(!String(decoding: data, as: UTF8.self).contains("defaultAccountID"))
        let reloaded = try await freshStore(f)
        #expect(await reloaded.defaultAccountID == nil)
        #expect(await reloaded.list().map(\.id) == [work.id])
    }

    @Test func theDefaultPersistsAndNilOrDefaultClearIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        #expect(try await f.accounts.setDefault(work.id) == work.id)
        #expect(await f.accounts.defaultAccountID == work.id)
        #expect(await f.accounts.listing().defaultAccountID == work.id)
        #expect(try await freshStore(f).defaultAccountID == work.id)

        #expect(try await f.accounts.setDefault(nil) == nil)
        #expect(try await freshStore(f).defaultAccountID == nil)

        _ = try await f.accounts.setDefault(work.id)
        // "default" is the Default account: cleared, never stored as "default".
        #expect(try await f.accounts.setDefault(Account.defaultID) == nil)
        #expect(await f.accounts.defaultAccountID == nil)
        let data = try Data(contentsOf: f.paths.accountsRoot.appending(path: "accounts.json"))
        #expect(!String(decoding: data, as: UTF8.self).contains("defaultAccountID"))
        #expect(try await freshStore(f).defaultAccountID == nil)
    }

    @Test func settingTheDefaultBumpsTheRevision() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let before = await f.accounts.listing().revision
        _ = try await f.accounts.setDefault(work.id)
        #expect(await f.accounts.listing().revision > before)
    }

    @Test func settingTheSameDefaultWritesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.setDefault(work.id)
        let file = f.paths.accountsRoot.appending(path: "accounts.json")
        let past = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        let revision = await f.accounts.listing().revision

        #expect(try await f.accounts.setDefault(work.id) == work.id)
        #expect(await f.accounts.listing().revision == revision)
        let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(modified == past)
    }

    @Test func aStoredDefaultIdLoadsAsNoDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try FileManager.default.createDirectory(at: f.paths.accountsRoot, withIntermediateDirectories: true)
        try Data(#"{"version":1,"accounts":[],"defaultAccountID":"default"}"#.utf8)
            .write(to: f.paths.accountsRoot.appending(path: "accounts.json"))
        try await f.accounts.load()
        #expect(await f.accounts.defaultAccountID == nil)
        #expect(await f.accounts.listing().defaultAccountID == nil)
    }

    @Test func anUnregisteredDefaultIsRefusedAndLeavesTheStoredOne() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.setDefault(work.id)
        await expectAccountError(.accountUnavailable) { try await f.accounts.setDefault("ghost") }
        #expect(await f.accounts.defaultAccountID == work.id)
        #expect(try await freshStore(f).defaultAccountID == work.id)
    }

    @Test func removingTheDefaultAccountClearsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let other = try await f.accounts.create(label: "Other")
        _ = try await f.accounts.setDefault(work.id)

        // Removing another account keeps it.
        try await f.accounts.remove(other.id)
        #expect(await f.accounts.defaultAccountID == work.id)

        try await f.accounts.remove(work.id)
        #expect(await f.accounts.defaultAccountID == nil)
        #expect(await f.accounts.listing().defaultAccountID == nil)
        #expect(try await freshStore(f).defaultAccountID == nil)
    }

    @Test func aRemoveThatCantSaveKeepsTheDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.setDefault(work.id)
        // The account's directory goes first; then the file can't be replaced.
        let root = f.paths.accountsRoot
        #expect(chmod(root.path, 0o500) == 0)
        defer { chmod(root.path, 0o700) }
        await #expect(throws: (any Error).self) { try await f.accounts.remove(work.id) }
        #expect(await f.accounts.defaultAccountID == work.id)
    }

    @Test func aDanglingDefaultOnDiskIsKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try FileManager.default.createDirectory(at: f.paths.accountsRoot, withIntermediateDirectories: true)
        try Data(#"{"version":1,"accounts":[],"defaultAccountID":"ghost"}"#.utf8)
            .write(to: f.paths.accountsRoot.appending(path: "accounts.json"))
        try await f.accounts.load()
        #expect(await f.accounts.defaultAccountID == "ghost")
    }

    // MARK: AccountService

    @Test func theServicePublishesTheDefaultAndRemovalClearsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        var events = f.hub.subscribe().makeAsyncIterator()

        #expect(try await service.setDefault(SetDefaultAccountParams(accountID: work.id)) == DefaultAccount(accountID: work.id))
        #expect(await nextDefault(&events) == DefaultAccount(accountID: work.id))
        #expect(await f.store.defaultAccountID == work.id)

        try await service.remove(work.id, force: false)
        #expect(await nextDefault(&events) == DefaultAccount(accountID: nil))
        #expect(await f.store.defaultAccountID == nil)
        #expect(await f.store.snapshot.defaultAccountID == nil)
    }

    @Test func theServiceRefusesAnUnknownDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        await expectAccountError(.accountUnavailable) { try await service.setDefault(SetDefaultAccountParams(accountID: "ghost")) }
        #expect(await f.store.defaultAccountID == nil)
    }

    // MARK: StateStore

    @Test(.timeLimit(.minutes(1))) func theStateStorePublishesTheDefaultOncePerChange() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let accounts = [Account(id: "work", label: "Work", createdAt: Date(timeIntervalSince1970: 1))]
        await f.store.setAccounts(accounts, defaultAccountIDs: [:], revision: 1)
        var events = f.hub.subscribe().makeAsyncIterator()
        let start = f.hub.lastSeq

        await f.store.setAccounts(accounts, defaultAccountIDs: [.claude: "work"], revision: 2)
        #expect(await events.next()?.event == .accountsDefault(DefaultAccount(accountID: "work")))
        #expect(f.hub.lastSeq == start + 1)
        #expect(await f.store.defaultAccountID == "work")
        #expect(await f.store.welcomeState().snapshot.defaultAccountID == "work")

        // The same value again publishes nothing.
        await f.store.setAccounts(accounts, defaultAccountIDs: [.claude: "work"], revision: 3)
        #expect(f.hub.lastSeq == start + 1)

        // An older revision is dropped.
        await f.store.setAccounts(accounts, defaultAccountIDs: [:], revision: 2)
        #expect(await f.store.defaultAccountID == "work")
        #expect(f.hub.lastSeq == start + 1)

        // Accounts and default changing together publish both, the default first.
        let more = accounts + [Account(id: "home", label: "Home", createdAt: Date(timeIntervalSince1970: 2))]
        await f.store.setAccounts(more, defaultAccountIDs: [.claude: "home"], revision: 4)
        #expect(await events.next()?.event == .accountsDefault(DefaultAccount(accountID: "home")))
        #expect(await events.next()?.event == .accountsUpdated(more))
    }

    // MARK: createSession

    @Test func withNoGlobalASessionHasNoPin() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        #expect(try await create(f, in: project, name: "a").accountID == nil)
    }

    @Test func aProjectThatInheritsTakesTheGlobal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.setDefault(work.id)
        let project = try await project(f)
        #expect(project.defaultAccountID == nil)
        #expect(try await create(f, in: project, name: "a").accountID == work.id)
    }

    @Test func aProjectsExplicitDefaultBeatsTheGlobal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.setDefault(work.id)
        let project = try await project(f)
        try await setProjectDefault(f, project, Account.defaultID)
        #expect(try await create(f, in: project, name: "a").accountID == nil)
    }

    @Test func aProjectsAccountBeatsTheGlobal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let other = try await f.accounts.create(label: "Other")
        _ = try await f.accounts.setDefault(work.id)
        let project = try await project(f)
        try await setProjectDefault(f, project, other.id)
        #expect(try await create(f, in: project, name: "a").accountID == other.id)
    }

    @Test func removingAProjectsAccountMakesItInheritTheGlobal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let other = try await f.accounts.create(label: "Other")
        _ = try await f.accounts.setDefault(work.id)
        let project = try await project(f)
        try await setProjectDefault(f, project, other.id)

        try await f.accountService().remove(other.id, force: false)

        #expect(await f.store.project(project.id)?.defaultAccountID == nil)
        #expect(try await create(f, in: project, name: "a").accountID == work.id)
    }

    @Test func aRequestForDefaultBeatsTheGlobal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.setDefault(work.id)
        let project = try await project(f)
        #expect(try await create(f, in: project, name: "a", account: Account.defaultID).accountID == nil)
    }

    @Test func aDanglingGlobalIsUnavailableAndCreatesNoWorktree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try FileManager.default.createDirectory(at: f.paths.accountsRoot, withIntermediateDirectories: true)
        try Data(#"{"version":1,"accounts":[],"defaultAccountID":"ghost"}"#.utf8)
            .write(to: f.paths.accountsRoot.appending(path: "accounts.json"))
        try await f.accounts.load()
        let project = try await project(f)
        await expectAccountError(.accountUnavailable) {
            try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: nil)))
        }
        #expect(await f.store.sessions(in: project.id).isEmpty)
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: f.paths.worktreesRoot.path)) ?? []
        #expect(entries.isEmpty)
    }

    // MARK: project.setDefaultAccount

    @Test func aProjectStoresAnExplicitDefaultAndNilInherits() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        let explicit = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: Account.defaultID))
        #expect(explicit.defaultAccountID == Account.defaultID)
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.project(project.id)?.defaultAccountID == Account.defaultID)

        let inherit = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: nil))
        #expect(inherit.defaultAccountID == nil)
    }

    // MARK: Request handler

    @Test(.timeLimit(.minutes(1))) func theHandlerRoutesSetDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, accounts: f.accountService(),
            hostID: ManagerFixture.host, gate: .test
        )
        let work = try await f.accounts.create(label: "Work")
        #expect(await h.handle(.accountSetDefault(SetDefaultAccountParams(accountID: work.id))) == .defaultAccount(DefaultAccount(accountID: work.id)))
        #expect(await f.store.welcomeState().snapshot.defaultAccountID == work.id)
        guard case let .failure(error) = await h.handle(.accountSetDefault(SetDefaultAccountParams(accountID: "ghost"))) else {
            Issue.record("expected a refusal"); return
        }
        #expect(error.code == .accountUnavailable)
        #expect(await h.handle(.accountSetDefault(SetDefaultAccountParams(accountID: nil))) == .defaultAccount(DefaultAccount(accountID: nil)))
    }

    @Test(.timeLimit(.minutes(1))) func aPairedRemoteDeviceMaySetTheDefault() async throws {
        let m = try await ManagerFixture.make()
        defer { m.temp.remove() }
        let handler = RequestHandler(
            manager: m.manager, store: m.store, agents: m.agents, terminals: m.terminals, accounts: m.accountService(),
            hostID: ManagerFixture.host, gate: .test
        )
        let work = try await m.accounts.create(label: "Work")
        let f = try await RemoteFixture(gate: .test, serverHandler: handler)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        #expect(try await peer.request(.accountSetDefault(SetDefaultAccountParams(accountID: work.id))) == .defaultAccount(DefaultAccount(accountID: work.id)))
        #expect(await m.accounts.defaultAccountID == work.id)
        await f.finish()
    }

    @Test func theDefaultEventReachesRemoteConnections() {
        #expect(!DaemonServer.isLocalOnly(.accountsDefault(DefaultAccount(accountID: "work"))))
    }
}
