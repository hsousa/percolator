import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimulatorTabRequestTests {
    private struct SetupFailed: Error {}

    private func seeded(_ f: ManagerFixture) async throws -> (RequestHandler, Session) {
        let h = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .sessionCreated(created) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            throw SetupFailed()
        }
        return (h, created.session)
    }

    @Test func openTabSetDeviceAndCloseWorkWithoutASimulatorService() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (h, session) = try await seeded(f)
        guard case let .simulatorTab(id) = await h.handle(.simulatorOpenTab(SimulatorOpenTabParams(sessionID: session.id))) else {
            Issue.record("expected simulatorTab"); return
        }
        #expect(id.host == ManagerFixture.host)
        #expect(await h.handle(.simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session.id, tabID: id, udid: SimulatorTabsTests.phone))) == .accepted)
        #expect(await f.store.session(session.id)?.simulatorTabs == [SimulatorTab(id: id, udid: SimulatorTabsTests.phone)])
        guard case .session = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, op: .closeTab(.simulator(id))))) else {
            Issue.record("expected the layout"); return
        }
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.simulatorTabs == nil)
        #expect(stored.effectiveLayout.region(of: .simulator(id)) == nil)
    }

    @Test func archivedAndUnknownSessionsAreRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (h, session) = try await seeded(f)
        let unknown = SessionID(host: ManagerFixture.host, local: "nope")
        guard case let .failure(missing) = await h.handle(.simulatorOpenTab(SimulatorOpenTabParams(sessionID: unknown))) else {
            Issue.record("expected failure"); return
        }
        #expect(missing.code == .notFound)
        guard case .session = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true))) else {
            Issue.record("expected archive"); return
        }
        guard case let .failure(archived) = await h.handle(.simulatorOpenTab(SimulatorOpenTabParams(sessionID: session.id))) else {
            Issue.record("expected failure"); return
        }
        #expect(archived.code == .invalidRequest)
    }

    @Test func setTabDeviceIsRefusedOnArchivedAndUnknownSessions() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (h, session) = try await seeded(f)
        guard case let .simulatorTab(id) = await h.handle(.simulatorOpenTab(SimulatorOpenTabParams(sessionID: session.id))) else {
            Issue.record("expected simulatorTab"); return
        }
        let unknown = SessionID(host: ManagerFixture.host, local: "nope")
        guard case let .failure(missing) = await h.handle(.simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: unknown, tabID: id, udid: SimulatorTabsTests.phone))) else {
            Issue.record("expected failure"); return
        }
        #expect(missing.code == .notFound)
        guard case .session = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true))) else {
            Issue.record("expected archive"); return
        }
        guard case let .failure(archived) = await h.handle(.simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session.id, tabID: id, udid: SimulatorTabsTests.phone))) else {
            Issue.record("expected failure"); return
        }
        #expect(archived.code == .invalidRequest)
        #expect(await f.store.session(session.id)?.simulatorTabs == [SimulatorTab(id: id)])
    }

    @Test func aSimulatorTabSurvivesARestartAndAnOlderFileLoadsWithoutOne() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (h, session) = try await seeded(f)
        guard case let .simulatorTab(id) = await h.handle(.simulatorOpenTab(SimulatorOpenTabParams(sessionID: session.id))) else {
            Issue.record("expected simulatorTab"); return
        }
        _ = await h.handle(.simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session.id, tabID: id, udid: SimulatorTabsTests.phone)))

        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let back = try #require(await reloaded.session(session.id))
        #expect(back.simulatorTabs == [SimulatorTab(id: id, udid: SimulatorTabsTests.phone)])
        #expect(back.effectiveLayout.region(of: .simulator(id)) == .side)

        let file = f.paths.projectDirectory(session.projectID).appending(path: "sessions.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let stripped = try #require(object["sessions"] as? [[String: Any]]).map { entry -> [String: Any] in
            var copy = entry
            copy.removeValue(forKey: "simulatorTabs")
            return copy
        }
        object["sessions"] = stripped
        try JSONSerialization.data(withJSONObject: object).write(to: file)

        let older = StateStore(paths: f.paths, hub: EventHub())
        _ = try await older.load()
        let loaded = try #require(await older.session(session.id))
        #expect(loaded.simulatorTabs == nil)
        do {
            _ = try LayoutEngine.apply(.openTab(.simulator(id), in: .main, at: nil), to: loaded.effectiveLayout, in: loaded)
            Issue.record("expected notFound")
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
    }
}
