import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The project tint through `project.updateSetting` (User layer): normalized, published, reset, kept across a restart,
/// and refused unless `#RRGGBB` (#248).
@Suite(.timeLimit(.minutes(1))) struct TintTests {
    @Test(.timeLimit(.minutes(1)))
    func setsNormalizesPublishesAndResets() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.settings?.effectiveTint == TintHex.builtInDefault)
        var events = f.hub.subscribe().makeAsyncIterator()

        let tinted = try await f.update(project, .tint, user: .set(.string("#1c7ed6")))
        #expect(tinted.settings?.effectiveTint == "#1C7ED6")
        #expect(await events.next()?.event == .projectUpserted(tinted))
        #expect(await f.store.project(project.id)?.settings?[.tint].user == .string("#1C7ED6"))

        let reset = try await f.update(project, .tint, user: .remove)
        #expect(reset.settings?[.tint].user == nil)
        #expect(reset.settings?.effectiveTint == TintHex.builtInDefault)
        #expect(await events.next()?.event == .projectUpserted(reset))
    }

    @Test(.timeLimit(.minutes(1)))
    func theTintSurvivesARestart() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, .tint, user: .set(.string("#7048E8")))

        // A fresh store and config reader (nothing cached from this daemon) resolve the tint from disk.
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        let stored = try #require(await reloaded.project(project.id))
        let configs = ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService())
        #expect(await configs.config(for: stored).tint == "#7048E8")
        #expect(ManagerFixture.value(.tint, in: f.localFile) == "#7048E8")
    }

    @Test(.timeLimit(.minutes(1)))
    func anythingButHashRRGGBBIsInvalidAndAnUnknownProjectIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        for bad in ["red", "#12", "#GGGGGG", "112233", " #112233"] {
            let error = await #expect(throws: ProtocolError.self) {
                try await f.update(project, .tint, user: .set(.string(bad)))
            }
            #expect(error?.code == .invalidTint, "\(bad)")
        }
        #expect(await f.store.project(project.id)?.settings?[.tint].user == nil)
        let missing = Project(id: ProjectID(host: ManagerFixture.host, local: "nope"), name: "n", path: "/", isGitRepository: false)
        let error = await #expect(throws: ProtocolError.self) {
            try await f.update(missing, .tint, user: .set(.string("#112233")))
        }
        #expect(error?.code == .notFound)
    }
}
