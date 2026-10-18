import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct TintTests {
    @Test(.timeLimit(.minutes(1)))
    func setsNormalizesPublishesAndResets() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.tint == nil)
        var events = f.hub.subscribe().makeAsyncIterator()

        let tinted = try await f.manager.setProjectTint(SetTintParams(projectID: project.id, tint: "#1c7ed6"))
        #expect(tinted.tint == "#1C7ED6")
        #expect(await events.next()?.event == .projectUpserted(tinted))
        #expect(await f.store.project(project.id)?.tint == "#1C7ED6")

        let reset = try await f.manager.setProjectTint(SetTintParams(projectID: project.id, tint: nil))
        #expect(reset.tint == nil)
        #expect(await events.next()?.event == .projectUpserted(reset))
    }

    @Test(.timeLimit(.minutes(1)))
    func theTintSurvivesARestart() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.setProjectTint(SetTintParams(projectID: project.id, tint: "#7048E8"))

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.project(project.id)?.tint == "#7048E8")
    }

    @Test(.timeLimit(.minutes(1)))
    func anythingButHashRRGGBBIsInvalidAndAnUnknownProjectIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        for bad in ["red", "#12", "#GGGGGG", "112233", " #112233"] {
            let error = await #expect(throws: ProtocolError.self) {
                try await f.manager.setProjectTint(SetTintParams(projectID: project.id, tint: bad))
            }
            #expect(error?.code == .invalidTint, "\(bad)")
        }
        #expect(await f.store.project(project.id)?.tint == nil)
        let missing = await #expect(throws: ProtocolError.self) {
            try await f.manager.setProjectTint(SetTintParams(projectID: ProjectID(host: ManagerFixture.host, local: "nope"), tint: "#112233"))
        }
        #expect(missing?.code == .notFound)
    }
}
