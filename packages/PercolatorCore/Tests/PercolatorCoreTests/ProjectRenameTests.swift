import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ProjectRenameTests {
    private func rename(_ f: ManagerFixture, _ id: ProjectID, _ name: String) async throws -> Project {
        try await f.manager.renameProject(ProjectRenameParams(projectID: id, name: name))
    }

    @Test(.timeLimit(.minutes(1)))
    func trimsAndRenamesTheProjectAndLeavesItsSessionsNames() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession(named: "snout")
        let renamed = try await rename(f, session.projectID, "  Snout Two \n")
        #expect(renamed.name == "Snout Two")
        #expect(await f.store.project(session.projectID)?.name == "Snout Two")
        #expect(await f.store.session(session.id)?.name == "snout")
    }

    @Test(.timeLimit(.minutes(1)))
    func anEmptyOrBlankNameIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        for bad in ["", "   ", "\n\t"] {
            let error = await #expect(throws: ProtocolError.self) { try await rename(f, project.id, bad) }
            #expect(error?.code == .invalidRequest)
        }
        #expect(await f.store.project(project.id)?.name == project.name)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownProjectIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let error = await #expect(throws: ProtocolError.self) {
            try await rename(f, ProjectID(host: ManagerFixture.host, local: "nope"), "x")
        }
        #expect(error?.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProjectWithoutSessionsRenames() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let path = f.repo.path
        let project = try await f.store.addProject(at: path) {
            Project(id: ProjectID(host: ManagerFixture.host), name: "old", path: path, isGitRepository: true)
        }
        let renamed = try await rename(f, project.id, "new")
        #expect(renamed.name == "new")
        #expect(await f.store.sessions(in: project.id).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeInTheAlphabeticalOrderRepublishesTheSidebar() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let a = try await f.store.addProject(at: "/x/a") {
            Project(id: ProjectID(host: ManagerFixture.host), name: "a", path: "/x/a", isGitRepository: false)
        }
        let b = try await f.store.addProject(at: "/x/b") {
            Project(id: ProjectID(host: ManagerFixture.host), name: "b", path: "/x/b", isGitRepository: false)
        }
        try await f.store.applySidebar([.setProjectSort(.alphabetical)])
        var events = f.hub.subscribe().makeAsyncIterator()
        let renamed = try await rename(f, b.id, "0")
        #expect(await events.next()?.event == .projectUpserted(renamed))
        guard case let .sidebar(layout)? = await events.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(layout.projectIDs == [b.id, a.id])
        // "0" -> "00" keeps the order: an upsert, no order event; the next event is the tint's.
        let again = try await rename(f, b.id, "00")
        #expect(await events.next()?.event == .projectUpserted(again))
        _ = try await f.update(a, .tint, user: .set(.string("#112233")))
        #expect(await events.next()?.event.name == "project.upserted")
    }

    @Test(.timeLimit(.minutes(1)))
    func theSameNamePublishesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        var events = f.hub.subscribe().makeAsyncIterator()
        let same = try await rename(f, project.id, " \(project.name) ")
        #expect(same.name == project.name)
        _ = try await f.update(project, .tint, user: .set(.string("#112233")))
        // The first event is the tint's: the rename published nothing.
        guard case .projectUpserted(let upserted)? = await events.next()?.event else { Issue.record("expected an upsert"); return }
        #expect(upserted.settings?.effectiveTint == "#112233")
    }
}
