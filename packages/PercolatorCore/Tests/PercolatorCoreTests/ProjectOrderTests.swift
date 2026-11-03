import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct ProjectOrderTests {
    static let host = HostID(rawValue: "test")
    static let grouped = ProjectGrouping(groupByParent: true)

    func makeStore() throws -> (TempDir, PercolatorPaths, EventHub, StateStore) {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        return (temp, paths, hub, StateStore(paths: paths, hub: hub))
    }

    func project(_ local: String, name: String? = nil, parent: String = "/x") -> Project {
        Project(id: ProjectID(host: Self.host, local: local), name: name ?? local, path: "\(parent)/\(local)", isGitRepository: false)
    }

    func session(_ local: String, in project: Project) -> Session {
        Session(
            id: SessionID(host: Self.host, local: local), projectID: project.id, name: local, workspace: .root,
            status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)
        )
    }

    func ids(_ locals: [String]) -> [ProjectID] {
        locals.map { ProjectID(host: Self.host, local: $0) }
    }

    /// Names are deliberately out of parent order: by name a, b, c, d; by parent (`/p`, `/q`, `/r`) then name: c, a, d, b.
    @discardableResult
    func seed(_ store: StateStore) async throws -> [Project] {
        let items = [
            project("a", name: "Alpha", parent: "/q"), project("b", name: "Bravo", parent: "/r"),
            project("c", name: "Charlie", parent: "/p"), project("d", name: "Delta", parent: "/q"),
        ]
        for item in items { try await store.addProject(at: item.path) { item } }
        return items
    }

    @Test func offOrdersByNameAndOnByParentThenName() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        #expect(await store.projectGrouping == .default)
        #expect(await store.projects.map(\.id.local) == ["a", "b", "c", "d"])
        #expect(try await store.setProjectGrouping(Self.grouped) == Self.grouped)
        #expect(await store.projects.map(\.id.local) == ["c", "a", "d", "b"])
        #expect(await store.snapshot.projects.map(\.id.local) == ["c", "a", "d", "b"])
        #expect(await store.snapshot.projectGrouping == Self.grouped)
        try await store.setProjectGrouping(.default)
        #expect(await store.projects.map(\.id.local) == ["a", "b", "c", "d"])
    }

    @Test func tiesAreBrokenByNameThenIDInBothModes() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        for item in [project("z", name: "same"), project("m", name: "same"), project("k", name: "Apple")] {
            try await store.addProject(at: item.path) { item }
        }
        #expect(await store.projects.map(\.id.local) == ["k", "m", "z"])
        try await store.setProjectGrouping(Self.grouped)
        #expect(await store.projects.map(\.id.local) == ["k", "m", "z"])
    }

    @Test func parentsCompareLikeNamesAndARootLevelProjectComesFirst() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let items = [project("a", parent: "/Code/app10"), project("b", parent: "/Code/app2"), project("c", parent: ""), project("d", parent: "/Code")]
        for item in items { try await store.addProject(at: item.path) { item } }
        try await store.setProjectGrouping(Self.grouped)
        // "/" < "/Code" < "/Code/app2" < "/Code/app10" (numeric-aware).
        #expect(await store.projects.map(\.id.local) == ["c", "d", "b", "a"])
    }

    @Test func settingTheGroupingPublishesOneOrderEventEvenWhenTheIDsDoNotMove() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        for item in [project("a"), project("b")] { try await store.addProject(at: item.path) { item } }
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        try await store.setProjectGrouping(Self.grouped)
        // One parent for everything: same ids, but the flag changed, so clients are told.
        #expect(await iterator.next()?.event == .projectsOrder(ProjectOrder(grouping: Self.grouped, ids: ids(["a", "b"]))))
        try await store.setProjectGrouping(.default)
        #expect(await iterator.next()?.event == .projectsOrder(ProjectOrder(grouping: .default, ids: ids(["a", "b"]))))
    }

    @Test func settingTheCurrentGroupingPublishesNothingAndWritesNothing() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        #expect(try await store.setProjectGrouping(.default) == .default)
        #expect(!FileManager.default.fileExists(atPath: paths.projectGroupingFile.path))
        try await store.setProjectGrouping(Self.grouped)
        try await store.setProjectGrouping(Self.grouped)
        try await store.setProjectGrouping(.default)
        #expect(await iterator.next()?.event == .projectsOrder(ProjectOrder(grouping: Self.grouped, ids: ids(["c", "a", "d", "b"]))))
        // The repeats published nothing: the next event is the change back.
        #expect(await iterator.next()?.event == .projectsOrder(ProjectOrder(grouping: .default, ids: ids(["a", "b", "c", "d"]))))
    }

    @Test func sessionMutationsPublishNoOrderInEitherMode() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let items = try await seed(store)
        for grouping in [ProjectGrouping.default, Self.grouped] {
            try await store.setProjectGrouping(grouping)
            let events = hub.subscribe()
            var iterator = events.makeAsyncIterator()
            let local = "s\(grouping.groupByParent)"
            try await store.insert(session(local, in: items[0]))
            try await store.updateSession(SessionID(host: Self.host, local: local)) { $0.lastActivityAt = Date(timeIntervalSince1970: 999) }
            try await store.applyLayout(.openTab(.diff, in: .main, at: nil), to: SessionID(host: Self.host, local: local))
            #expect(await iterator.next()?.event.name == "session.upserted")
            #expect(await iterator.next()?.event.name == "session.upserted")
            #expect(await iterator.next()?.event.name == "session.upserted")
            // Nothing else came between: the next event is the flag change.
            try await store.setProjectGrouping(ProjectGrouping(groupByParent: !grouping.groupByParent))
            #expect(await iterator.next()?.event.name == "projects.order")
        }
    }

    @Test func updateProjectPublishesOrderOnlyWhenTheIDsMove() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        let a = ProjectID(host: Self.host, local: "a")
        // A trust change keeps the order: upsert only.
        try await store.updateProject(a) { $0.trustedConfigHash = "h" }
        #expect(await iterator.next()?.event.name == "project.upserted")
        // Renaming a past the others reorders: one upsert, then one order event.
        try await store.updateProject(a) { $0.name = "Zulu" }
        #expect(await iterator.next()?.event.name == "project.upserted")
        #expect(await iterator.next()?.event == .projectsOrder(ProjectOrder(grouping: .default, ids: ids(["b", "c", "d", "a"]))))
        // Nothing else was published in between: the flag change is next.
        try await store.setProjectGrouping(Self.grouped)
        #expect(await iterator.next()?.event == .projectsOrder(ProjectOrder(grouping: Self.grouped, ids: ids(["c", "d", "a", "b"]))))
    }

    @Test func addProjectPublishesUpsertThenOrderWithTheNewIDInPlaceInGroupedMode() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        try await store.setProjectGrouping(Self.grouped)  // c, a, d, b
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        let added = project("e", name: "Echo", parent: "/p")
        try await store.addProject(at: added.path) { added }
        #expect(await iterator.next()?.event == .projectUpserted(added))
        #expect(await iterator.next()?.event == .projectsOrder(ProjectOrder(grouping: Self.grouped, ids: ids(["c", "e", "a", "d", "b"]))))
        // Re-adding the same path publishes nothing: the next event is the flag change.
        try await store.addProject(at: added.path) { added }
        try await store.setProjectGrouping(.default)
        #expect(await iterator.next()?.event.name == "projects.order")
    }

    @Test func theFlagSurvivesARestartAndLoadsWithoutAProjectsDirectory() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        try await store.setProjectGrouping(Self.grouped)
        #expect(FileManager.default.fileExists(atPath: paths.projectGroupingFile.path))
        #expect(paths.projectGroupingFile.lastPathComponent == "project-grouping.json")
        try FileManager.default.removeItem(at: paths.projectsRoot)
        let reloaded = StateStore(paths: paths, hub: EventHub())
        #expect(try await reloaded.load().isEmpty)
        #expect(await reloaded.projectGrouping == Self.grouped)
        #expect(await reloaded.snapshot.projectGrouping == Self.grouped)
    }

    @Test func theFlagSurvivesARestartWithProjects() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        try await store.setProjectGrouping(Self.grouped)
        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.projects.map(\.id.local) == ["c", "a", "d", "b"])
    }

    @Test func aMissingFileLeavesTheDefault() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        #expect(try await store.load().isEmpty)
        #expect(await store.projectGrouping == .default)
    }

    @Test func aCorruptFileIsQuarantinedAndReportedAndTheDefaultStays() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        try Data("not json".utf8).write(to: paths.projectGroupingFile)
        let issues = try await store.load()
        #expect(await store.projectGrouping == .default)
        #expect(issues.map(\.file) == [paths.projectGroupingFile.path])
        #expect(!FileManager.default.fileExists(atPath: paths.projectGroupingFile.path))
        // A later change writes a fresh file.
        try await store.setProjectGrouping(Self.grouped)
        #expect(FileManager.default.fileExists(atPath: paths.projectGroupingFile.path))
    }

    @Test func aHostileFileOfTheWrongShapeLeavesTheDefaultAndNeverThrows() async throws {
        for text in [#"{"version":1,"grouping":{"groupByParent":"yes"}}"#, #"{"version":1}"#, "[]", #"{"version":1,"grouping":null}"#] {
            let (temp, paths, _, store) = try makeStore()
            defer { temp.remove() }
            try Data(text.utf8).write(to: paths.projectGroupingFile)
            _ = try await store.load()
            #expect(await store.projectGrouping == .default)
        }
    }

    @Test func aNewerFileLeavesTheDefaultAndIsLeftInPlace() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let text = #"{"version":99,"grouping":{"groupByParent":true}}"#
        try Data(text.utf8).write(to: paths.projectGroupingFile)
        _ = try await store.load()
        #expect(await store.projectGrouping == .default)
        #expect(try String(contentsOf: paths.projectGroupingFile, encoding: .utf8) == text)
    }

    @Test func loadSetsTheBaselineSoOnlyARealChangeIsPublished() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let hub = EventHub()
        let reloaded = StateStore(paths: paths, hub: hub)
        try await reloaded.load()
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        try await reloaded.setProjectGrouping(.default)  // already current: nothing
        try await reloaded.setProjectGrouping(Self.grouped)
        guard case let .projectsOrder(order)? = await iterator.next()?.event else { Issue.record("expected an order event"); return }
        #expect(order.ids == ids(["c", "a", "d", "b"]))
    }
}
