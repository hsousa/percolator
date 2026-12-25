import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorCore

/// #894: the dev app's sample sidebar (`scripts/demo-sidebar.sh`) shows every state and shape the sidebar has.
@Suite(.timeLimit(.minutes(1))) struct DemoSidebarSeedTests {
    static let host = HostID(rawValue: "demo")
    static let now = Date(timeIntervalSince1970: 1_000_000)

    private func seeded() async throws -> (StateStore, TempDir) {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let store = StateStore(paths: paths, hub: EventHub())
        try await DemoSidebarSeed.apply(to: store, host: Self.host, folder: temp.url.appending(path: "demo").path, now: Self.now)
        return (store, temp)
    }

    private func allSessions(_ store: StateStore) async -> [Session] {
        var all: [Session] = []
        for project in await store.projects { all += await store.sessions(in: project.id) }
        return all
    }

    private func model(_ store: StateStore) async -> SidebarModel {
        SidebarModel(
            projects: await store.projects, sessions: await allSessions(store), layout: await store.sidebar, now: Self.now
        )
    }

    @Test func theSampleShowsEveryRowGlyph() async throws {
        let (store, temp) = try await seeded()
        defer { temp.remove() }
        let glyphs = Set(await model(store).sections.flatMap(\.rows).map(\.glyph))
        // `building`/`queued` (#924) are drawn from a row's queue slot, the merge queue's (#1592) from its landing, never
        // from the model.
        let expected = Set(SidebarModel.GlyphState.allCases).subtracting([.building, .queued, .mergeQueued, .merging])
        #expect(glyphs == expected, "missing: \(expected.subtracting(glyphs))")
    }

    @Test func theSampleShowsEveryRollupAndEveryShape() async throws {
        let (store, temp) = try await seeded()
        defer { temp.remove() }
        let model = await model(store)
        let worsts = Set(model.sections.compactMap(\.rollup.worst))
        #expect(worsts == Set(SidebarModel.Rollup.Worst.allCases))
        #expect(model.sections.contains { $0.rollup.count == 0 }, "an empty project")
        #expect(model.sections.contains { $0.rollup.count == 1 }, "a single session")
        #expect(model.sections.contains { $0.rollup.count >= 6 }, "a long project")
        #expect(model.sections.contains { $0.group == nil }, "a top-level project")
        #expect(model.items.contains { if case .group = $0 { true } else { false } }, "a group")
        #expect(model.sections.filter { $0.group != nil }.count >= 3, "a group of several projects")
        #expect(model.sections.contains { $0.name.count > 24 }, "a long project name")
        #expect(model.sections.flatMap(\.rows).contains { $0.name.count > 40 }, "a long session title")
        #expect(model.sections.flatMap(\.rows).contains { $0.sharedWorkspace }, "a shared folder")
        #expect(model.sections.flatMap(\.rows).contains { $0.kind == .worktree } && model.sections.flatMap(\.rows).contains { $0.kind == .root })
        #expect(model.sections.flatMap(\.rows).contains { $0.runningTasks > 0 })
    }

    /// #1592, #1604: every step of a landing, both kinds of pause and of approval, each about sessions of the sample.
    @Test func theSampleShowsEveryMergeQueueState() async throws {
        let (store, temp) = try await seeded()
        defer { temp.remove() }
        let queues = await store.snapshot.mergeQueues
        let sessions = Set(await allSessions(store).map(\.id))
        let entries = queues.flatMap(\.entries)
        #expect(Set(entries.map(\.state)) == [.waiting, .rebasing, .verifying, .pushing])
        #expect(Set(queues.flatMap(\.recent).map(\.state)) == [.landed, .returned])
        #expect(queues.contains { $0.pause?.reason == .person } && queues.contains { $0.pause?.output != nil })
        #expect(queues.contains { $0.request?.replaces != nil } && queues.contains { $0.request != nil && $0.request?.replaces == nil })
        #expect(entries.contains { $0.archivesSession == true } && entries.contains { $0.awaitsConsent == true })
        #expect(queues.contains { $0.pause != nil } && queues.contains { $0.request != nil } && queues.contains { !$0.recent.isEmpty })
        #expect((entries + queues.flatMap(\.recent)).allSatisfy { sessions.contains($0.sessionID) })
        #expect(await store.projects.allSatisfy { !$0.isGitRepository }, "the real queue leaves them alone")
    }

    @Test func aReloadedHomeHoldsTheSameSample() async throws {
        let (store, temp) = try await seeded()
        defer { temp.remove() }
        await store.flush()
        let reloaded = StateStore(paths: PercolatorPaths(root: temp.url), hub: EventHub())
        try await reloaded.load()
        let (reloadedProjects, projects) = (await reloaded.projects.count, await store.projects.count)
        let (reloadedSessions, sessions) = (await allSessions(reloaded).count, await allSessions(store).count)
        let (reloadedEntries, entries) = (await reloaded.sidebar.entries, await store.sidebar.entries)
        #expect(reloadedProjects == projects && reloadedSessions == sessions && reloadedEntries == entries)
    }

    @Test func applyingTwiceAddsNothing() async throws {
        let (store, temp) = try await seeded()
        defer { temp.remove() }
        let before = (await store.projects.count, await allSessions(store).count)
        try await DemoSidebarSeed.apply(to: store, host: Self.host, folder: temp.url.appending(path: "demo").path, now: Self.now)
        let after = (await store.projects.count, await allSessions(store).count)
        #expect(after == before)
    }

    @Test func onlyADebugDaemonWithTheSwitchSeeds() {
        #expect(DemoSidebarSeed.isRequested(environment: ["PERCOLATOR_DEMO_SIDEBAR": "1"], debug: true))
        #expect(!DemoSidebarSeed.isRequested(environment: ["PERCOLATOR_DEMO_SIDEBAR": "1"], debug: false))
        #expect(!DemoSidebarSeed.isRequested(environment: [:], debug: true))
        #expect(!DemoSidebarSeed.isRequested(environment: ["PERCOLATOR_DEMO_SIDEBAR": "0"], debug: true))
    }
}
