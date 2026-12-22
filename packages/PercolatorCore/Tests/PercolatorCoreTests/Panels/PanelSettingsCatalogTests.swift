import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Settings > Panels (#1429) in the daemon: `panel.catalog` lists one scope of the host (bundled + host, or one project's
/// root checkout) without running anything, approving a project panel names the project, the last run of each panel is
/// remembered per scope, and the interval and refresh overrides are kept apart for host and project panels.
@Suite(.timeLimit(.minutes(1))) struct PanelSettingsCatalogTests {
    typealias Rig = PanelServiceTests.Rig

    private func catalog(_ rig: Rig, project: ProjectID? = nil) async throws -> [PanelInfo] {
        let response = await rig.handler.handle(.panelCatalog(PanelCatalogParams(projectID: project)))
        guard case .panels(let panels) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return panels
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    private var bundledManifest: String { #"{"panelAPI":1,"capabilities":[],"title":"Bundled","run":"./run","refresh":{"every":120,"hidden":"always"}}"# }

    @Test func theHostCatalogListsBundledAndHostPanelsWithWhatEachReplaces() async throws {
        let rig = try await Rig.make(bundled: true)
        defer { rig.f.temp.remove() }
        let bundled = rig.f.temp.url.appending(path: "bundled", directoryHint: .isDirectory)
        try PanelFake.install(at: bundled.appending(path: "prs", directoryHint: .isDirectory), manifest: bundledManifest)
        try PanelFake.install(at: bundled.appending(path: "board", directoryHint: .isDirectory), manifest: bundledManifest)
        try PanelFake.install(at: rig.hostFolder, manifest: #"{"panelAPI":1,"capabilities":[],"title":"Mine","run":"./run","refresh":5}"#)
        // A project panel is never in the host's list.
        try PanelFake.install(at: rig.projectPanels.appending(path: "local", directoryHint: .isDirectory))

        let panels = try await catalog(rig)
        #expect(panels.map(\.name) == ["board", "prs"])
        #expect(panels[0].source == .bundled && panels[0].shadows == nil && panels[0].refresh == PanelRefreshInfo(every: 120, hidden: .always))
        #expect(panels[1].source == .host && panels[1].shadows == .bundled && panels[1].title == "Mine")
        // A manifest's interval is shown as the daemon applies it: raised to 10 s.
        #expect(panels[1].refresh == PanelRefreshInfo(every: 10, hidden: .backoff))
        #expect(panels.allSatisfy { !$0.needsApproval && $0.approval == nil && $0.lastRun == nil })
        #expect(PanelFake.runs(in: rig.data) == 0)
    }

    @Test func aProjectCatalogListsItsRootCheckoutsPanelsWithTheirApproval() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try PanelFake.install(at: rig.projectFolder)
        try PanelFake.install(at: rig.projectPanels.appending(path: "own", directoryHint: .isDirectory), manifest: #"{"panelAPI":1}"#)

        let panels = try await catalog(rig, project: rig.session.projectID)
        #expect(panels.map(\.name) == ["own", "prs"])
        #expect(panels[0].error != nil && panels[0].shadows == nil && panels[0].refresh == nil)
        let hash = try PanelFolderHash.hash(of: rig.projectFolder)
        #expect(panels[1].source == .project && panels[1].shadows == .host && panels[1].needsApproval)
        #expect(panels[1].approval == PanelApproval(panel: "prs", path: rig.projectFolder.path, hash: hash, changed: false, capabilities: PanelCommand.Verb.allCases.filter(\.needsCapability).map(\.rawValue)))
        #expect(PanelFake.runs(in: rig.data) == 0)

        _ = await rig.trust(hash)
        let approved = try await catalog(rig, project: rig.session.projectID)
        #expect(!approved[1].needsApproval && approved[1].approval == nil)

        let unknown = ProjectID(host: rig.session.projectID.host, local: "nope")
        #expect(code(await rig.handler.handle(.panelCatalog(PanelCatalogParams(projectID: unknown)))) == .notFound)
    }

    @Test func approvingFromSettingsNamesTheProjectAndRerunsItsTabs() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let tab = try await rig.open()
        let waiting = try await rig.view(tab) { $0.approval != nil }
        let hash = try #require(waiting.approval?.hash)
        let project = rig.session.projectID

        let stale = await rig.handler.handle(.panelTrust(PanelTrustParams(projectID: project, panel: "prs", hash: "0000")))
        #expect(code(stale) == .panelUntrusted)
        var both = PanelTrustParams(projectID: project, panel: "prs", hash: hash)
        both.sessionID = rig.session.id
        #expect(code(await rig.handler.handle(.panelTrust(both))) == .invalidRequest)
        var neither = both
        neither.sessionID = nil
        neither.projectID = nil
        #expect(code(await rig.handler.handle(.panelTrust(neither))) == .invalidRequest)

        #expect(await rig.handler.handle(.panelTrust(PanelTrustParams(projectID: project, panel: "prs", hash: hash))) == .accepted)
        #expect(await rig.f.store.project(project)?.trustedPanels?["prs"] == hash)
        _ = try await rig.view(tab) { PanelFake.title($0.tree) == "One" }
    }

    @Test func approvingAHostPanelFromSettingsIsRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        let response = await rig.handler.handle(.panelTrust(PanelTrustParams(projectID: rig.session.projectID, panel: "prs", hash: "h")))
        #expect(code(response) == .panelNotFound)
    }

    @Test func eachPanelsLastRunIsRememberedPerScope() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        try rig.write("warming up", "stderr")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }

        let host = try #require(try await catalog(rig).first)
        let run = try #require(host.lastRun)
        #expect(run.error == nil && run.stderr == "warming up" && run.milliseconds != nil)

        // A failing check of the same panel is its newer run.
        try rig.write("2", "status")
        try rig.write("boom", "stderr")
        _ = await rig.handler.handle(.panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs")))
        let failed = try #require(try await catalog(rig).first?.lastRun)
        #expect(failed.error?.exitCode == 2 && failed.stderr == "boom")

        // The project's panel of the same name has a run of its own, none yet.
        try PanelFake.install(at: rig.projectFolder)
        #expect(try await catalog(rig, project: rig.session.projectID).first?.lastRun == nil)
        #expect(try await catalog(rig).first?.lastRun?.error?.exitCode == 2)
    }

    @Test func removingAProjectForgetsItsPanelsLastRuns() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let project = rig.session.projectID
        let hash = try PanelFolderHash.hash(of: rig.projectFolder)
        _ = await rig.trust(hash)
        _ = await rig.handler.handle(.panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs")))
        #expect(await rig.panels.lastRunCount == 1)
        await rig.panels.forget(project: project)
        #expect(await rig.panels.lastRunCount == 0)
    }
}

/// The interval and refresh overrides in force for a tab (#1429): the host's `panels.every|refresh.<name>` for host and
/// bundled panels, the project's `panels.project.<id>.…` for its own panels, never the other's.
@Suite(.timeLimit(.minutes(1))) struct PanelScopedOverrideTests {
    typealias Rig = PanelServiceRefreshTests.Rig

    @Test func theHostIntervalOverrideReplacesTheManifestsAndUnsetRestoresIt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        await rig.panels.start(visibility: SessionVisibility(), hub: rig.f.hub)
        let tab = try await rig.open(refresh: #"{"every":60,"hidden":"always"}"#)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(60) })

        var settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, panelEvery: ["prs": 300])
        await rig.f.store.setHostSettings(settings)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(300) })

        // A project's override of a panel of the same name is the project panel's, not this host panel's.
        settings.panelEvery = nil
        settings.projectPanels = [rig.session.projectID.local: PanelOverrides(refresh: ["prs": .paused], every: ["prs": 30])]
        await rig.f.store.setHostSettings(settings)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(60) })
        await rig.panels.stop()
    }

    /// #1516: the project's interval and mode for a host panel, each falling back to the host's on its own.
    @Test func aHostPanelFollowsItsProjectsRefreshThenTheHosts() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        await rig.panels.start(visibility: SessionVisibility(), hub: rig.f.hub)
        let tab = try await rig.open(refresh: #"{"every":60,"hidden":"always"}"#)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(60) })
        let project = rig.session.projectID.local

        var settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, panelEvery: ["prs": 300])
        settings.projectPanels = [project: PanelOverrides(host: HostPanelOverrides(every: ["prs": 30]))]
        await rig.f.store.setHostSettings(settings)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(30) })
        settings.projectPanels = [project: PanelOverrides(host: HostPanelOverrides(refresh: ["prs": .always]))]
        await rig.f.store.setHostSettings(settings)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(300) })
        settings.projectPanels = [project: PanelOverrides(host: HostPanelOverrides(refresh: ["prs": .paused]))]
        await rig.f.store.setHostSettings(settings)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == nil })
        settings.projectPanels = ["elsewhere": PanelOverrides(host: HostPanelOverrides(refresh: ["prs": .paused], every: ["prs": 30]))]
        await rig.f.store.setHostSettings(settings)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(300) })
        await rig.panels.stop()
    }

    @Test func aProjectPanelFollowsItsProjectsOverridesOnly() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        await rig.panels.start(visibility: SessionVisibility(), hub: rig.f.hub)
        let folder = PanelCatalog.projectPanels(in: rig.f.repo).appending(path: "prs", directoryHint: .isDirectory)
        try PanelFake.install(at: folder, manifest: #"{"panelAPI":1,"capabilities":[],"title":"P","run":"./run","refresh":{"every":60,"hidden":"always"}}"#)
        try PanelFake.write(PanelFake.tree("One"), "out.json", in: rig.data)
        let hash = try PanelFolderHash.hash(of: folder)
        _ = await rig.handler.handle(.panelTrust(PanelTrustParams(projectID: rig.session.projectID, panel: "prs", hash: hash)))
        let response = await rig.handler.handle(.panelOpen(PanelOpenParams(sessionID: rig.session.id, panel: "prs")))
        guard case .panelTab(let tab) = response else { throw PanelServiceTests.Unexpected(response: response) }
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(60) })

        var settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, panelRefresh: ["prs": .paused], panelEvery: ["prs": 300])
        await rig.f.store.setHostSettings(settings)
        #expect(await staysFalse(for: .milliseconds(100)) { await rig.panels.armedGap(of: tab.id) != .seconds(60) })

        settings.projectPanels = [rig.session.projectID.local: PanelOverrides(every: ["prs": 30])]
        await rig.f.store.setHostSettings(settings)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(30) })
        settings.projectPanels = [rig.session.projectID.local: PanelOverrides(refresh: ["prs": .paused], every: ["prs": 30])]
        await rig.f.store.setHostSettings(settings)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == nil })
        await rig.panels.stop()
    }
}
