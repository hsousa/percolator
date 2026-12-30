import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Panel tabs running end to end through `RequestHandler` (#1417, ADR 0050): open needs a panel in scope, the first view
/// runs it, state changes and folder changes rerun it, a project panel waits for the person's approval of its folder's
/// hash (again after any change), a failed run keeps the last tree, a newer run supersedes an older one, a closed tab
/// stops.
@Suite(.timeLimit(.minutes(1))) struct PanelServiceTests {
    struct Rig {
        let f: ManagerFixture
        let handler: RequestHandler
        let panels: PanelService
        let watching: FakeWatching
        let session: Session
        let data: URL

        static func make(bundled: Bool = false, imageFetcher: PanelImageFetcher = PanelImageFetcher()) async throws -> Rig {
            let f = try await ManagerFixture.make()
            let session = try await f.rootSession(named: "mine")
            let data = f.temp.url.appending(path: "panel-data", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            let watching = FakeWatching()
            let panels = PanelService(
                store: f.store, catalog: PanelCatalog(bundled: bundled ? f.temp.url.appending(path: "bundled", directoryHint: .isDirectory) : nil, host: f.paths.panels),
                origins: f.paths.panelOrigins,
                runner: PanelRunner(environment: PanelFake.environment(data)), hostID: ManagerFixture.host, watching: watching,
                trash: PanelFake.trash(into: f.temp.url.appending(path: "trash", directoryHint: .isDirectory)),
                imageHosts: PanelImageHosts(database: f.database, host: ManagerFixture.host), imageFetcher: imageFetcher)
            let handler = RequestHandler(
                manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, files: FileService(store: f.store, clock: ManualClock()),
                hostID: ManagerFixture.host, gate: .test, panels: panels,
                attachments: AttachmentService(store: f.attachmentStore, locate: { [store = f.store] agent in
                    guard let session = await store.session(containingAgent: agent) else { return nil }
                    return (session.projectID, session.id)
                }))
            return Rig(f: f, handler: handler, panels: panels, watching: watching, session: session, data: data)
        }

        var hostFolder: URL { f.paths.panels.appending(path: "prs", directoryHint: .isDirectory) }
        var projectPanels: URL { PanelCatalog.projectPanels(in: f.repo) }
        var projectFolder: URL { projectPanels.appending(path: "prs", directoryHint: .isDirectory) }

        func write(_ text: String, _ name: String) throws { try PanelFake.write(text, name, in: data) }

        func open(_ panel: String = "prs", props: [String: JSONValue]? = nil) async throws -> PanelTab {
            let response = await handler.handle(.panelOpen(PanelOpenParams(sessionID: session.id, panel: panel, props: props)))
            guard case .panelTab(let tab) = response else { throw Unexpected(response: response) }
            return tab
        }

        func view(_ tab: PanelTab) async throws -> PanelView {
            try await panels.view(of: PanelTabTarget(sessionID: session.id, tabID: tab.id))
        }

        /// Waits until the tab's view passes `condition`, returning it.
        func view(_ tab: PanelTab, where condition: @escaping (PanelView) -> Bool) async throws -> PanelView {
            var last: PanelView?
            _ = try await waitFor {
                last = try await view(tab)
                return last.map(condition) ?? false
            }
            return try #require(last)
        }

        func trust(_ hash: String) async -> Response {
            await handler.handle(.panelTrust(PanelTrustParams(sessionID: session.id, panel: "prs", hash: hash)))
        }
    }

    struct Unexpected: Error { let response: Response }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    @Test func openingAnUnknownPanelFailsAndAHostPanelRunsOnOpen() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let missing = await rig.handler.handle(.panelOpen(PanelOpenParams(sessionID: rig.session.id, panel: "prs")))
        #expect(code(missing) == .panelNotFound)
        #expect(await rig.f.store.session(rig.session.id)?.panelTabs == nil)

        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let tab = try await rig.open()
        let view = try await rig.view(tab) { $0.tree != nil && !$0.running }
        #expect(PanelFake.title(view.tree) == "One" && view.error == nil && view.approval == nil && view.updatedAt != nil)
        #expect(PanelFake.runs(in: rig.data) == 1)
        let input = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: rig.data.appending(path: "seen.json")))
        #expect(input["event"] == .object(["kind": .string("open")]))
        #expect(input["context"]?["path"] == .string(rig.f.repo.path))
    }

    @Test func aStateChangeRerunsWithTheNewStateAndAnUnchangedOneDoesnt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        try rig.write(PanelFake.tree("Two"), "out.json")
        let params = PanelSetStateParams(sessionID: rig.session.id, tabID: tab.id, state: ["q": .string("bug")])
        #expect(await rig.handler.handle(.panelSetState(params)) == .accepted)
        let view = try await rig.view(tab) { PanelFake.title($0.tree) == "Two" && !$0.running }
        #expect(view.error == nil)
        let input = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: rig.data.appending(path: "seen.json")))
        #expect(input["event"] == .object(["kind": .string("state")]) && input["state"] == .object(["q": .string("bug")]))
        #expect(await rig.handler.handle(.panelSetState(params)) == .accepted)
        #expect(await staysFalse(for: .milliseconds(300)) { PanelFake.runs(in: rig.data) > 2 })
    }

    @Test func aFailedRunKeepsTheLastTreeAndTheNextGoodOneClearsTheError() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("Good"), "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        try rig.write("1", "status")
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .reload)
        let failed = try await rig.view(tab) { $0.error != nil }
        #expect(PanelFake.title(failed.tree) == "Good" && failed.error?.exitCode == 1 && !failed.running)
        try FileManager.default.removeItem(at: rig.data.appending(path: "status"))
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .reload)
        #expect(try await rig.view(tab) { $0.error == nil && !$0.running }.tree != nil)
    }

    @Test func aBadManifestShowsAsTheRunsError() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: #"{"panelAPI":9,"title":"T","run":"./run"}"#)
        let tab = try await rig.open()
        let view = try await rig.view(tab) { $0.error != nil }
        #expect(view.error?.message == "This panel needs a newer Percolator (panelAPI 9)" && view.tree == nil)
        #expect(PanelFake.runs(in: rig.data) == 0)
    }

    @Test func aProjectPanelRunsOnlyOnceItsFolderIsApproved() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder)
        try rig.write(PanelFake.tree("Project"), "out.json")
        let tab = try await rig.open()
        let waiting = try await rig.view(tab) { $0.approval != nil }
        let approval = try #require(waiting.approval)
        #expect(approval.panel == "prs" && approval.path == rig.projectFolder.path && !approval.changed && approval.hash.count == 64)
        #expect(approval.hash == (try PanelFolderHash.hash(of: rig.projectFolder)))
        #expect(PanelFake.runs(in: rig.data) == 0 && waiting.tree == nil && !waiting.running)

        #expect(code(await rig.trust(String(repeating: "0", count: 64))) == .panelUntrusted)
        #expect(await rig.f.store.project(rig.session.projectID)?.trustedPanels == nil)
        #expect(await rig.trust(approval.hash) == .accepted)
        #expect(await rig.f.store.project(rig.session.projectID)?.trustedPanels == ["prs": approval.hash])
        let ran = try await rig.view(tab) { $0.tree != nil && !$0.running }
        #expect(ran.approval == nil && PanelFake.title(ran.tree) == "Project")
        let input = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: rig.data.appending(path: "seen.json")))
        #expect(input["event"] == .object(["kind": .string("reload")]))
    }

    @Test func aChangedProjectPanelAsksAgainAndKeepsItsLastTree() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder)
        try rig.write(PanelFake.tree("Approved"), "out.json")
        let tab = try await rig.open()
        let hash = try #require(try await rig.view(tab) { $0.approval != nil }.approval?.hash)
        #expect(await rig.trust(hash) == .accepted)
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        let runs = PanelFake.runs(in: rig.data)

        try Data("# edited".utf8).write(to: rig.projectFolder.appending(path: "notes.md"))
        rig.watching.fire(in: rig.projectPanels)
        let asked = try await rig.view(tab) { $0.approval != nil }
        #expect(asked.approval?.changed == true && asked.approval?.hash != hash && PanelFake.title(asked.tree) == "Approved")
        #expect(PanelFake.runs(in: rig.data) == runs)
        #expect(code(await rig.trust(hash)) == .panelUntrusted)
    }

    @Test func trustingAHostPanelOrAnUnknownOneIsRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        #expect(code(await rig.trust("h")) == .invalidRequest)
        try FileManager.default.removeItem(at: rig.hostFolder)
        #expect(code(await rig.trust("h")) == .panelNotFound)
    }

    @Test func aFolderChangeRerunsAndARemovedPanelSaysSo() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        #expect(await rig.panels.watchedRoots == [rig.f.paths.panels.path])

        try rig.write(PanelFake.tree("Two"), "out.json")
        rig.watching.fire(in: rig.f.paths.panels)
        let input = try await rig.view(tab) { PanelFake.title($0.tree) == "Two" && !$0.running }
        #expect(input.error == nil)

        try FileManager.default.removeItem(at: rig.hostFolder)
        rig.watching.fire(in: rig.f.paths.panels)
        let gone = try await rig.view(tab) { $0.error != nil }
        #expect(gone.error?.message == "There's no panel named prs here" && PanelFake.title(gone.tree) == "Two")
    }

    @Test func aNewerRunSupersedesOneInFlight() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write("", "hang")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.running }
        #expect(await waitFor { PanelFake.runs(in: rig.data) == 1 })
        try FileManager.default.removeItem(at: rig.data.appending(path: "hang"))
        try rig.write(PanelFake.tree("Fresh"), "out.json")
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .reload)
        let view = try await rig.view(tab) { $0.tree != nil && !$0.running }
        #expect(PanelFake.title(view.tree) == "Fresh" && view.error == nil)
    }

    @Test func closingTheTabStopsItsRunAndItsWatch() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write("", "hang")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.running }
        let closed = await rig.handler.handle(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, ops: [.closeTab(.panel(tab.id))])))
        guard case .session = closed else { throw Unexpected(response: closed) }
        #expect(await rig.panels.watchedRoots.isEmpty)
        #expect(code(await rig.handler.handle(.panelView(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id)))) == .notFound)
    }

    /// A tab closed some other way (no `forget`): its next run finds it gone and drops it with its watch.
    @Test func aRunForATabThatIsGoneDropsIt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        _ = try await rig.f.manager.applyLayout(LayoutApplyParams(sessionID: rig.session.id, ops: [.closeTab(.panel(tab.id))]))
        #expect(await rig.panels.watchedRoots == [rig.f.paths.panels.path])
        rig.watching.fire(in: rig.f.paths.panels)
        #expect(await waitFor { await rig.panels.watchedRoots.isEmpty })
        #expect(PanelFake.runs(in: rig.data) == 1)
    }

    @Test func anUnreadableProjectFolderIsAnErrorNotAnApproval() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder)
        let locked = rig.projectFolder.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let tab = try await rig.open()
        let view = try await rig.view(tab) { $0.error != nil }
        #expect(view.error?.message == "Couldn't read the panel's folder" && view.approval == nil)
        #expect(PanelFake.runs(in: rig.data) == 0)
    }

    @Test func revokingTheProjectsTrustAsksForItsPanelsAgain() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder)
        try rig.write(PanelFake.tree("Approved"), "out.json")
        let tab = try await rig.open()
        let hash = try #require(try await rig.view(tab) { $0.approval != nil }.approval?.hash)
        #expect(await rig.trust(hash) == .accepted)
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        let revoked = await rig.handler.handle(.projectSetTrust(SetTrustParams(projectID: rig.session.projectID, hash: nil)))
        guard case .project = revoked else { throw Unexpected(response: revoked) }
        #expect(await rig.f.store.project(rig.session.projectID)?.trustedPanels == nil)
        let asked = try await rig.view(tab) { $0.approval != nil }
        #expect(asked.approval?.hash == hash && asked.approval?.changed == false)
    }

    @Test func archivingTheSessionOrRemovingItsProjectStopsItsPanels() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write("", "hang")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.running }
        await rig.panels.forget(sessions: [SessionID(host: ManagerFixture.host, local: "other")])
        #expect(await rig.panels.watchedRoots == [rig.f.paths.panels.path])
        await rig.panels.forget(sessions: [rig.session.id])
        #expect(await rig.panels.watchedRoots.isEmpty)

        _ = try await rig.view(tab) { $0.running }
        let archived = await rig.handler.handle(.sessionArchive(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true)))
        guard case .session = archived else { throw Unexpected(response: archived) }
        #expect(await rig.panels.watchedRoots.isEmpty)
    }

    @Test func nothingRunsOnceStopped() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write("", "hang")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.running }
        #expect(await waitFor { PanelFake.runs(in: rig.data) == 1 })
        await rig.panels.stop()
        #expect(await rig.panels.watchedRoots.isEmpty)
        let view = try await rig.view(tab)
        #expect(!view.running && view.tree == nil)
        #expect(await staysFalse(for: .milliseconds(300)) { PanelFake.runs(in: rig.data) > 1 })
    }

    @Test func anApprovalSurvivesARestart() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder)
        let tab = try await rig.open()
        let hash = try #require(try await rig.view(tab) { $0.approval != nil }.approval?.hash)
        #expect(await rig.trust(hash) == .accepted)
        let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.project(rig.session.projectID)?.trustedPanels == ["prs": hash])
    }
}
