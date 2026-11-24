import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct BrowserRequestTests {
    private struct SetupFailed: Error {}

    private func seeded(_ f: ManagerFixture) async throws -> (RequestHandler, Session) {
        let h = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .sessionCreated(created) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            throw SetupFailed()
        }
        return (h, created.session)
    }

    @Test func browserOpenAnswersTheTabAndShowsItInTheSideRegionByDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (h, session) = try await seeded(f)
        let response = await h.handle(.browserOpen(BrowserOpenParams(sessionID: session.id, url: "http://localhost:5173/")))
        guard case let .browserTab(id) = response else { Issue.record("expected browserTab, got \(response)"); return }
        #expect(id.host == ManagerFixture.host)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.browserTabs == [BrowserTab(id: id, url: "http://localhost:5173/")])
        #expect(stored.layout?.side == [.browser(id)])
        #expect(stored.layout?.sideCollapsed == false)
        // The same URL again: the same tab.
        guard case .browserTab(id) = await h.handle(.browserOpen(BrowserOpenParams(sessionID: session.id, url: "http://localhost:5173/", region: .main))) else {
            Issue.record("expected the same tab"); return
        }
    }

    @Test func browserSetAppearanceIsAcceptedStoredAndClearable() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (h, session) = try await seeded(f)
        guard case let .browserTab(id) = await h.handle(.browserOpen(BrowserOpenParams(sessionID: session.id, url: ""))) else {
            Issue.record("expected browserTab"); return
        }
        #expect(await h.handle(.browserSetAppearance(BrowserSetAppearanceParams(tabID: id, appearance: .dark))) == .accepted)
        #expect(await f.store.session(session.id)?.browserTabs == [BrowserTab(id: id, url: "", appearance: .dark)])
        #expect(await h.handle(.browserSetAppearance(BrowserSetAppearanceParams(tabID: id, appearance: nil))) == .accepted)
        #expect(await f.store.session(session.id)?.browserTabs == [BrowserTab(id: id, url: "")])
    }

    @Test func browserSetAppearanceOfAnUnknownTabIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (h, _) = try await seeded(f)
        let ghost = BrowserTabID(host: ManagerFixture.host, local: "ghost")
        guard case let .failure(error) = await h.handle(.browserSetAppearance(BrowserSetAppearanceParams(tabID: ghost, appearance: .light))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .notFound)
    }

    @Test func badURLsAndArchivedSessionsAreRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (h, session) = try await seeded(f)
        guard case let .failure(bad) = await h.handle(.browserOpen(BrowserOpenParams(sessionID: session.id, url: "file://server/etc/hosts"))) else {
            Issue.record("expected failure"); return
        }
        #expect(bad.code == .invalidRequest)
        guard case .session = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true))) else {
            Issue.record("expected archive"); return
        }
        guard case let .failure(archived) = await h.handle(.browserOpen(BrowserOpenParams(sessionID: session.id, url: ""))) else {
            Issue.record("expected failure"); return
        }
        #expect(archived.code == .invalidRequest)
    }

    @Test func layoutCloseTabRemovesTheBrowserTab() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (h, session) = try await seeded(f)
        guard case let .browserTab(id) = await h.handle(.browserOpen(BrowserOpenParams(sessionID: session.id, url: ""))),
              case let .session(updated) = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, op: .closeTab(.browser(id))))) else {
            Issue.record("expected open and close"); return
        }
        #expect(updated.browserTabs == nil)
        #expect(updated.layout?.region(of: .browser(id)) == nil)
    }
}
