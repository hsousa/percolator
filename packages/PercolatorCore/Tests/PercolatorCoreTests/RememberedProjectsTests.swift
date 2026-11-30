import Foundation
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing
@testable import PercolatorCore

private actor Seen {
    private(set) var value = false
    func set(_ new: Bool) { value = new }
}

/// Settings of a removed project come back when its folder is added again (#250).
@Suite(.timeLimit(.minutes(1))) struct RememberedProjectsTests {
    private static let codex: ProviderID = "codex"

    private func fixture() async throws -> ManagerFixture {
        try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), AliasProvider(Self.codex, modes: [], efforts: [])]))
    }

    private func remove(_ f: ManagerFixture, _ project: Project) async throws {
        _ = try await f.manager.removeProject(project.id, removeWorktrees: false, force: true)
    }

    private func writeRepoConfig(_ f: ManagerFixture, _ json: String) throws {
        try json.write(to: f.repo.appending(path: ".percolator.json"), atomically: true, encoding: .utf8)
    }

    private func trust(_ f: ManagerFixture, _ project: Project) async throws -> ProjectTrustStatus {
        try await f.manager.projectTrust(ProjectTarget(projectID: project.id))
    }

    private func entry(_ name: String = "Kept", account: AccountID? = nil, provider: ProviderID? = nil) -> RememberedProjects.Entry {
        RememberedProjects.Entry(
            name: name, trustedConfigHash: "h", defaultAccountID: account, defaultProvider: provider, removedAt: Date(timeIntervalSince1970: 1)
        )
    }

    /// The stored rows' json, by path.
    private func remembered(_ f: ManagerFixture) throws -> [String: String] { try storedRows(f.database, .rememberedProject) }

    // MARK: Restore

    @Test(.timeLimit(.minutes(1)))
    func reAddRestoresNameTrustAccountAndProviderThenDeletesTheEntry() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        try writeRepoConfig(f, #"{"terminals": [{"name": "build", "command": "make"}]}"#)
        let work = try await f.accounts.create(label: "Work", provider: Self.codex)
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Renamed"))
        let hash = try #require(try await trust(f, project).hash)
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: hash))
        _ = try await f.manager.setProjectDefault(SetProjectDefaultParams(projectID: project.id, provider: Self.codex, accountID: work.id))
        try await remove(f, project)
        #expect(try remembered(f).keys.sorted() == [f.repo.canonicalized.path])

        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.id != project.id)
        #expect(again.name == "Renamed")
        #expect(again.trustedConfigHash == hash)
        #expect(again.defaultAccountID == work.id)
        #expect(again.defaultProvider == Self.codex)
        #expect(try await trust(f, again).state == .trusted)
        #expect(try remembered(f).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func reAddAfterTheGatedContentChangedShowsTrustChanged() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        try writeRepoConfig(f, #"{"terminals": [{"name": "build", "command": "make"}]}"#)
        let project = try await f.manager.addProject(path: f.repo.path)
        let hash = try #require(try await trust(f, project).hash)
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: hash))
        try await remove(f, project)
        try writeRepoConfig(f, #"{"terminals": [{"name": "build", "command": "make && evil"}]}"#)

        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.trustedConfigHash == hash)
        #expect(try await trust(f, again).state == .changed)
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAnAccountClearsItFromRememberedEntries() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))
        try await remove(f, project)
        try await f.accountService().remove(work.id, force: true)
        let stored = await f.manager.rememberedProjects.entry(for: f.repo.canonicalized.path, caseInsensitive: false)
        #expect(stored?.name == project.name)
        #expect(stored?.defaultAccountID == nil)

        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.defaultAccountID == nil)
        #expect(again.name == project.name)
    }

    @Test(.timeLimit(.minutes(1)))
    func clearAccountKeepsTheEntryAndDropsOnlyThatAccount() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let store = f.manager.rememberedProjects
        await store.remember(path: "/a", entry: entry("A", account: "w"), caseInsensitive: false)
        await store.remember(path: "/b", entry: entry("B", account: "other"), caseInsensitive: false)
        await store.clearAccount("w")
        #expect(await store.entry(for: "/a", caseInsensitive: false)?.defaultAccountID == nil)
        #expect(await store.entry(for: "/a", caseInsensitive: false)?.name == "A")
        #expect(await store.entry(for: "/b", caseInsensitive: false)?.defaultAccountID == "other")
    }

    // MARK: Case

    @Test func matchingFollowsTheCaseRule() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let store = f.manager.rememberedProjects
        await store.remember(path: "/x/Foo", entry: entry(), caseInsensitive: true)
        #expect(await store.entry(for: "/x/foo", caseInsensitive: true) != nil)
        #expect(await store.entry(for: "/x/foo", caseInsensitive: false) == nil)
        #expect(await store.entry(for: "/x/Foo", caseInsensitive: false) != nil)
        await store.forget(path: "/x/foo", caseInsensitive: false)
        #expect(await store.entry(for: "/x/Foo", caseInsensitive: false) != nil)
        await store.forget(path: "/x/foo", caseInsensitive: true)
        #expect(await store.entry(for: "/x/Foo", caseInsensitive: false) == nil)
    }

    @Test func caseSensitiveEntriesStayDistinct() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let store = f.manager.rememberedProjects
        await store.remember(path: "/x/Foo", entry: entry("Upper"), caseInsensitive: false)
        await store.remember(path: "/x/foo", entry: entry("Lower"), caseInsensitive: false)
        #expect(await store.entry(for: "/x/Foo", caseInsensitive: false)?.name == "Upper")
        #expect(await store.entry(for: "/x/foo", caseInsensitive: false)?.name == "Lower")
    }

    /// Exercises the case-insensitive branch whatever the volume: the rule is injected into `addProject`.
    @Test(.timeLimit(.minutes(1)))
    func anEntryUnderAnotherCaseIsRestoredWhenTheCaseRuleIsInsensitive() async throws {
        for insensitive in [true, false] {
            let f = try await fixture(); defer { f.temp.remove() }
            await f.manager.setCaseInsensitiveOverrideForTesting(insensitive)
            let path = f.repo.canonicalized.path
            let variant = (path as NSString).deletingLastPathComponent + "/" + (path as NSString).lastPathComponent.uppercased()
            await f.manager.rememberedProjects.remember(path: variant, entry: entry("Variant"), caseInsensitive: true)
            let added = try await f.manager.addProject(path: f.repo.path)
            #expect((added.name == "Variant") == insensitive)
            let left = await f.manager.rememberedProjects.entry(for: variant, caseInsensitive: true)
            #expect((left == nil) == insensitive)
        }
    }

    @Test(.timeLimit(.minutes(1)), .enabled(if: URL(fileURLWithPath: NSTemporaryDirectory()).isOnCaseInsensitiveVolume, "needs a case-insensitive volume"))
    func reAddWithAnotherCaseSpellingRestoresOnACaseInsensitiveVolume() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Renamed"))
        try await remove(f, project)
        let variant = f.repo.deletingLastPathComponent().appending(path: f.repo.lastPathComponent.uppercased(), directoryHint: .isDirectory)
        // The folder's own (canonical) spelling is what is stored, so the variant resolves to the same entry.
        let again = try await f.manager.addProject(path: variant.path)
        #expect(again.name == "Renamed")
    }

    // MARK: Tolerant reads

    @Test(.timeLimit(.minutes(1)))
    func aCorruptOrWronglyShapedRowIsIgnoredAndRemovalReplacesIt() async throws {
        for garbage in ["{not json", "[1,2]", "{}", #"{"name":"x"}"#] {
            let f = try await fixture(); defer { f.temp.remove() }
            try seedRow(f.database, .rememberedProject, id: f.repo.canonicalized.path, garbage)
            let project = try await f.manager.addProject(path: f.repo.path)
            #expect(project.name == "snout")
            _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Renamed"))
            try await remove(f, project)
            // The garbage was replaced by the new entry.
            let again = try await f.manager.addProject(path: f.repo.path)
            #expect(again.name == "Renamed")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnreadableTableFailsNeitherAddNorRemove() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        try f.database.dropTable(.rememberedProject)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await remove(f, project)
        #expect(await f.store.project(project.id) == nil)
        #expect(await f.manager.rememberedProjects.entry(for: f.repo.canonicalized.path, caseInsensitive: false) == nil)
        #expect(try await f.manager.addProject(path: f.repo.path).name == "snout")
    }

    @Test func withoutADatabaseNothingIsRemembered() async {
        let store = RememberedProjects(database: nil)
        await store.remember(path: "/a", entry: entry(account: "w"), caseInsensitive: false)
        await store.clearAccount("w")
        #expect(await store.entry(for: "/a", caseInsensitive: false) == nil)
        await store.forget(path: "/a", caseInsensitive: false)
    }

    // MARK: Removal ordering

    @Test(.timeLimit(.minutes(1)))
    func theEntryHoldsTheSettingsAtCommitNotAtTheStartOfTheRemoval() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        try writeRepoConfig(f, #"{"terminals": [{"name": "build", "command": "make"}]}"#)
        let project = try await f.manager.addProject(path: f.repo.path)
        let hash = try #require(try await trust(f, project).hash)
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: hash))
        let manager = f.manager
        await manager.setBeforeProjectCommitForTesting {
            _ = try? await manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: nil))
            _ = try? await manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Late"))
        }
        try await remove(f, project)
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.trustedConfigHash == nil)
        #expect(again.name == "Late")
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedCommitLeavesNoEntry() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try Data("x".utf8).write(to: f.paths.root.appending(path: "removed-projects"))
        await #expect(throws: ProtocolError.self) { try await f.manager.removeProject(project.id, removeWorktrees: false, force: true) }
        #expect(await f.manager.rememberedProjects.entry(for: f.repo.canonicalized.path, caseInsensitive: false) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func theEntryIsWrittenBeforeTheCommitAndAnAddInBetweenIsBusy() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let manager = f.manager
        let path = f.repo.canonicalized.path
        let seen = Seen()
        await manager.setAfterProjectRememberedForTesting {
            let present = await manager.rememberedProjects.entry(for: path, caseInsensitive: false) != nil
            let busy: Bool
            do { _ = try await manager.addProject(path: path); busy = false } catch let error as ProtocolError { busy = error.code == .sessionBusy } catch { busy = false }
            let stillThere = await manager.rememberedProjects.entry(for: path, caseInsensitive: false) != nil
            await seen.set(present && busy && stillThere)
        }
        try await remove(f, project)
        #expect(await seen.value)
    }

    // MARK: Account races

    @Test(.timeLimit(.minutes(1)))
    func anAccountRemovedDuringTheRestoreIsNotLeftOnTheProject() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))
        try await remove(f, project)
        let service = f.accountService()
        await f.manager.setAfterRestoreAccountCheckForTesting { try? await service.remove(work.id, force: true) }
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(await f.store.project(again.id)?.defaultAccountID == nil)
        #expect(await f.store.project(again.id)?.name == project.name)
    }

    @Test(.timeLimit(.minutes(1)))
    func oneBadRowIsDroppedWithoutLosingTheOthers() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let path = f.repo.canonicalized.path
        let good = #"{"name":"Good","removedAt":"2026-01-01T00:00:00Z"}"#
        let huge = String(repeating: "x", count: 5000)
        let bad = [
            "/bad/json": "{not json",
            "/bad/type": #"{"name":5,"removedAt":"2026-01-01T00:00:00Z"}"#,
            "/bad/empty": #"{"name":"","removedAt":"2026-01-01T00:00:00Z"}"#,
            "/bad/huge": #"{"name":"\#(huge)","removedAt":"2026-01-01T00:00:00Z"}"#,
            "relative/path": good,
            "/bad/date": #"{"name":"x","removedAt":"yesterday"}"#,
        ]
        for (key, json) in bad { try seedRow(f.database, .rememberedProject, id: key, json) }
        try seedRow(f.database, .rememberedProject, id: path, good)
        let store = f.manager.rememberedProjects
        for key in bad.keys {
            #expect(await store.entry(for: key, caseInsensitive: false) == nil)
        }
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.name == "Good")
    }

    // MARK: Persistence and edges

    @Test(.timeLimit(.minutes(1)))
    func entriesSurviveADaemonRestart() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Renamed"))
        try await remove(f, project)

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let manager = SessionManager(
            store: reloaded, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: f.paths), agents: f.agents,
            terminals: f.terminals, accounts: f.accounts, paths: f.paths, database: f.database, hostID: ManagerFixture.host,
            now: { ManagerFixture.now }
        )
        #expect(try await manager.addProject(path: f.repo.path).name == "Renamed")
    }

    @Test(.timeLimit(.minutes(1)))
    func reAddingARegisteredPathLeavesTheEntryUntouched() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        await f.manager.rememberedProjects.remember(path: f.repo.canonicalized.path, entry: entry("Stale"), caseInsensitive: false)
        let before = try remembered(f)
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.id == project.id)
        #expect(again.name == project.name)
        #expect(try remembered(f) == before)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingAccountAndAnUnregisteredProviderAreSkippedWhileTheRestRestores() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let path = f.repo.canonicalized.path
        await f.manager.rememberedProjects.remember(
            path: path, entry: entry("Kept", account: "gone", provider: "nonesuch"), caseInsensitive: false
        )
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.name == "Kept")
        #expect(again.trustedConfigHash == "h")
        #expect(again.defaultAccountID == nil)
        #expect(again.defaultProvider == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedWriteOnRemoveDoesNotFailTheRemoval() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        try f.database.blockWrites(to: .rememberedProject)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await remove(f, project)
        #expect(await f.store.project(project.id) == nil)
        #expect(try await f.manager.addProject(path: f.repo.path).name == "snout")
    }
}
