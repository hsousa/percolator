import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #750: the Settings page's worktree pool rows and Empty Pool, as rules.
@Suite(.timeLimit(.minutes(1))) struct WorktreePoolSettingsTests {
    static let id = ProjectID(host: HostID(rawValue: "h"), local: "p")

    static func project(
        counts: WorktreePoolCounts? = nil, entries: [ProjectSettingKey: ProjectSettingEntry]? = nil
    ) -> Project {
        let defaults: [ProjectSettingKey: ProjectSettingEntry] = [
            .reuseWorktrees: ProjectSettingEntry(inherited: .bool(true)), .poolMaxFree: ProjectSettingEntry(inherited: .int(4)),
            .poolIdleDays: ProjectSettingEntry(inherited: .int(7)), .poolWipe: ProjectSettingEntry(inherited: .strings([])),
        ]
        var project = Project(id: id, name: "P", path: "/p", isGitRepository: true)
        project.settings = ProjectSettings(entries: entries ?? defaults, sharedAvailable: true)
        project.worktreePool = counts
        return project
    }

    @Test func valuesAreTheEffectiveOnesWithBuiltInsWhenMissing() {
        var entries = [ProjectSettingKey: ProjectSettingEntry]()
        entries[.poolMaxFree] = ProjectSettingEntry(user: .int(2), shared: .int(6), inherited: .int(4))
        entries[.poolWipe] = ProjectSettingEntry(shared: .strings(["*.profraw", "*.log"]))
        entries[.reuseWorktrees] = ProjectSettingEntry(user: .bool(false), inherited: .bool(true))
        let pool = WorktreePoolSettings(project: Self.project(entries: entries))
        #expect(pool.enabled == false && pool.maxFree == 2 && pool.idleDays == 7 && pool.wipe == ["*.profraw", "*.log"])
        #expect(pool.wipeText == "*.profraw, *.log")
        // An older daemon's settings without the keys: the built-ins.
        let bare = WorktreePoolSettings(project: Self.project(entries: [:]))
        #expect(bare.enabled && bare.maxFree == 4 && bare.idleDays == 7 && bare.wipe.isEmpty && bare.wipeText.isEmpty)
    }

    @Test func theCountLineAndEmptyPool() {
        let none = WorktreePoolSettings(project: Self.project())
        #expect(none.countText == "No worktrees" && !none.canEmpty)
        let some = WorktreePoolSettings(project: Self.project(counts: WorktreePoolCounts(free: 2, held: 1)))
        #expect(some.countText == "2 free · 1 in use" && some.canEmpty)
        #expect(some.confirmTitle == "Empty the worktree pool?")
        #expect(some.confirmMessage.contains("2 free worktrees"))
        let one = WorktreePoolSettings(project: Self.project(counts: WorktreePoolCounts(free: 1, held: 0)))
        #expect(one.countText == "1 free · 0 in use" && one.confirmMessage.contains("1 free worktree "))
        let held = WorktreePoolSettings(project: Self.project(counts: WorktreePoolCounts(free: 0, held: 3)))
        #expect(held.countText == "0 free · 3 in use" && !held.canEmpty)
    }

    @Test func wipeTextSplitsOnCommasAndNewlinesTrimmedWithoutBlanksOrRepeats() {
        #expect(WorktreePoolSettings.parseWipe(" *.profraw ,\n build/*.log,, *.profraw\n ") == ["*.profraw", "build/*.log"])
        #expect(WorktreePoolSettings.parseWipe("  ").isEmpty)
    }

    @Test func aWriteBackToTheInheritedValueRemovesTheUserValue() {
        var entries = [ProjectSettingKey: ProjectSettingEntry]()
        entries[.poolMaxFree] = ProjectSettingEntry(user: .int(2), inherited: .int(4))
        let pool = WorktreePoolSettings(project: Self.project(entries: entries))
        #expect(pool.write(.int(4), key: .poolMaxFree) == SettingWrite(key: .poolMaxFree, user: .remove))
        #expect(pool.write(.int(3), key: .poolMaxFree) == SettingWrite(key: .poolMaxFree, user: .set(.int(3))))
        // Shared holds it: choosing Shared's value drops the override; the inherited value is then a User override.
        entries[.poolMaxFree] = ProjectSettingEntry(user: .int(2), shared: .int(6), inherited: .int(4))
        let shared = WorktreePoolSettings(project: Self.project(entries: entries))
        #expect(shared.write(.int(6), key: .poolMaxFree) == SettingWrite(key: .poolMaxFree, user: .remove))
        #expect(shared.write(.int(4), key: .poolMaxFree) == SettingWrite(key: .poolMaxFree, user: .set(.int(4))))
        // Nothing to remove: no request.
        #expect(WorktreePoolSettings(project: Self.project()).write(.int(4), key: .poolMaxFree) == nil)
    }

    @Test func theWipeWriteSendsTheParsedList() {
        let pool = WorktreePoolSettings(project: Self.project())
        #expect(pool.wipeWrite(" *.log ", baseline: "") == SettingWrite(key: .poolWipe, user: .set(.strings(["*.log"]))))
        // The same list as now: nothing to send.
        #expect(pool.wipeWrite(" , ", baseline: "") == nil)
    }

    @Test func anUntouchedWipeFieldNeverWritesItsStaleText() {
        // The field was seeded with "*.a"; the list changed elsewhere to "*.b" while it had focus.
        var entries = [ProjectSettingKey: ProjectSettingEntry]()
        entries[.poolWipe] = ProjectSettingEntry(shared: .strings(["*.b"]), inherited: .strings([]))
        let pool = WorktreePoolSettings(project: Self.project(entries: entries))
        #expect(pool.wipeWrite("*.a", baseline: "*.a") == nil)
        #expect(pool.wipeWrite("*.c", baseline: "*.a") == SettingWrite(key: .poolWipe, user: .set(.strings(["*.c"]))))
    }

    @Test func theOverrideLineShowsTheNewKindsAsText() {
        #expect(ProjectSettingValue.bool(true).scopeDisplay == "On" && ProjectSettingValue.bool(false).scopeDisplay == "Off")
        #expect(ProjectSettingValue.int(12).scopeDisplay == "12")
        #expect(ProjectSettingValue.strings(["a", "b"]).scopeDisplay == "a, b" && ProjectSettingValue.strings([]).scopeDisplay == "None")
    }

    @Test func rangesAreTheDaemonsRules() {
        #expect(WorktreePoolSettings.maxFreeRange == WorktreePoolRules.maxFreeRange)
        #expect(WorktreePoolSettings.idleDaysRange == WorktreePoolRules.idleDaysRange)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreWorktreePoolTests {
    @Test func emptyingSendsTheRequestAndAnswersTheCounts() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { request in
            guard case .projectEmptyWorktreePool(let target) = request, target.projectID == WorktreePoolSettingsTests.id else {
                return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
            }
            return .worktreePool(WorktreePoolCounts(free: 0, held: 1))
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(try await store.emptyWorktreePool(WorktreePoolSettingsTests.id) == WorktreePoolCounts(free: 0, held: 1))
        await store.stop()
    }

    @Test func aRefusalIsThrown() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { _ in .failure(ProtocolError(code: .notFound, message: "gone")) }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await #expect { try await store.emptyWorktreePool(WorktreePoolSettingsTests.id) } throws: {
            ($0 as? ProtocolError)?.code == .notFound
        }
        await store.stop()
    }

    @Test func anotherAnswerIsUnexpected() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { _ in .accepted }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await #expect(throws: ClientError.self) { try await store.emptyWorktreePool(WorktreePoolSettingsTests.id) }
        await store.stop()
    }

    @Test func theCountsArriveWithTheProjectUpsert() async {
        let project = Fixtures.project()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project])) { _ in .accepted }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        var updated = project
        updated.worktreePool = WorktreePoolCounts(free: 3, held: 0)
        link.emit(1, .projectUpserted(updated))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.projects.first?.worktreePool == WorktreePoolCounts(free: 3, held: 0))
        await store.stop()
    }
}
