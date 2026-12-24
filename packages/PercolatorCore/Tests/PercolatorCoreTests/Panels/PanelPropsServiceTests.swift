import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Prop values set in Settings (#1486, ADR 0055) reaching runs: default < Settings < the tab's own, kept apart for host and
/// project panels; a change reruns the open tabs of that panel only; the list and a check use the values in force.
@Suite(.timeLimit(.minutes(1))) struct PanelPropsServiceTests {
    typealias Rig = PanelServiceTests.Rig
    static let manifest = #"{"panelAPI":1,"capabilities":[],"title":"P","run":"./run","props":{"repo":{"default":"x","ask":true},"limit":10}}"#

    private func settings(_ props: [String: [String: JSONValue]]? = nil) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, panelProps: props)
    }

    /// The project's own values for `panel`, as its config files' refresh stores them.
    private func here(_ props: [String: JSONValue], panel: String = "prs", applied: Bool = true, shared: [String: JSONValue]? = nil, _ rig: Rig) async {
        let project = rig.session.projectID
        let layers = PanelSettingLayers(user: PanelSettings(props: props), userApplied: applied, shared: shared.map { PanelSettings(props: $0) })
        await rig.f.store.setSettings(project, ProjectSettings(panels: [panel: layers]))
        await rig.panels.projectChanged(project)
    }

    private func seen(_ rig: Rig) -> JSONValue? {
        (try? Data(contentsOf: rig.data.appending(path: "seen.json"))).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
    }

    /// Waits for the run that `change` causes.
    private func nextRun(_ rig: Rig, of tab: PanelTab, after change: () async -> Void) async throws {
        let before = PanelFake.runs(in: rig.data)
        await change()
        #expect(await waitFor { PanelFake.runs(in: rig.data) == before + 1 })
        _ = try await rig.view(tab) { !$0.running }
    }

    private func opened(_ rig: Rig, _ panel: String = "prs", props: [String: JSONValue]? = nil) async throws -> PanelTab {
        let before = PanelFake.runs(in: rig.data)
        let tab = try await rig.open(panel, props: props)
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        #expect(PanelFake.runs(in: rig.data) == before + 1)
        return tab
    }

    @Test func aChangedValueRerunsTheTabAndItsOwnPropsStillWin() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        let tab = try await opened(rig, props: ["repo": .string("own")])
        #expect(seen(rig)?["props"] == .object(["repo": .string("own"), "limit": .number(10)]))

        try await nextRun(rig, of: tab) { await rig.panels.setOverrides(settings: settings(["prs": ["repo": .string("saved"), "limit": .number(5)]])) }
        #expect(seen(rig)?["props"] == .object(["repo": .string("own"), "limit": .number(5)]))
        #expect(seen(rig)?["event"]?["kind"] == .string("reload"))

        // A value of the wrong type is ignored; no value at all is the default again.
        try await nextRun(rig, of: tab) { await rig.panels.setOverrides(settings: settings(["prs": ["limit": .string("many")]])) }
        #expect(seen(rig)?["props"]?["limit"] == .number(10))
    }

    @Test func anotherPanelsValuesDontRerunAHostPanel() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        _ = try await opened(rig)
        await rig.panels.setOverrides(settings: settings(["other": ["limit": .number(5)]]))
        await here(["limit": .number(1)], panel: "other", rig)
        #expect(await staysFalse(for: .milliseconds(200)) { PanelFake.runs(in: rig.data) > 1 })
    }

    @Test func aProjectPanelGetsItsProjectsValuesOnly() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        _ = await rig.trust(try PanelFolderHash.hash(of: rig.projectFolder))
        await rig.panels.setOverrides(settings: settings(["prs": ["limit": .number(5)]]))
        let tab = try await opened(rig)
        #expect(seen(rig)?["props"]?["limit"] == .number(10))
        try await nextRun(rig, of: tab) { await here(["limit": .number(1)], rig) }
        #expect(seen(rig)?["props"]?["limit"] == .number(1))
        // One that doesn't fit falls to the default, never to the host's.
        try await nextRun(rig, of: tab) { await here(["limit": .string("many")], rig) }
        #expect(seen(rig)?["props"]?["limit"] == .number(10))
    }

    @Test func theListAndACheckUseTheValuesInForce() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        await rig.panels.setOverrides(settings: settings(["prs": ["limit": .number(5), "repo": .number(3), "gone": .bool(true)]]))
        let fields = [PanelProp(name: "limit", defaultValue: .number(10)), PanelProp(name: "repo", defaultValue: .string("x"), ask: true)]
        for request in [Request.panelCatalog(PanelCatalogParams()), .panelList(PanelListParams(sessionID: rig.session.id))] {
            guard case .panels(let panels) = await rig.handler.handle(request) else { Issue.record("no list for \(request)"); continue }
            #expect(panels.first?.propFields == fields)
            #expect(panels.first?.propValues == ["limit": .number(5), "repo": .string("x")])
            // An app from before 218 asks for whatever `props` holds: the asked ones only.
            #expect(panels.first?.props == ["repo": .string("x")])
        }
        _ = await rig.handler.handle(.panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs", props: ["repo": .string("own")])))
        #expect(seen(rig)?["props"] == .object(["limit": .number(5), "repo": .string("own")]))
    }

    // MARK: A project's values for host panels (#1516, ADR 0058)

    @Test func aHostPanelTakesItsProjectsValuesThenTheHostsThenTheDefault() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        await rig.panels.setOverrides(settings: settings(["prs": ["limit": .number(5), "repo": .string("host")]]))
        await here(["limit": .number(1)], shared: ["limit": .number(2)], rig)
        let tab = try await opened(rig)
        #expect(seen(rig)?["props"] == .object(["limit": .number(1), "repo": .string("host")]))

        // One that doesn't fit falls to the next layer: the shared one, the host's, then the default.
        try await nextRun(rig, of: tab) { await here(["limit": .string("many")], shared: ["limit": .number(2)], rig) }
        #expect(seen(rig)?["props"]?["limit"] == .number(2))
        try await nextRun(rig, of: tab) { await here(["limit": .string("many")], shared: ["limit": .bool(true)], rig) }
        #expect(seen(rig)?["props"]?["limit"] == .number(5))
        try await nextRun(rig, of: tab) { await rig.panels.setOverrides(settings: settings(["prs": ["limit": .bool(true)]])) }
        #expect(seen(rig)?["props"] == .object(["limit": .number(10), "repo": .string("x")]))
    }

    /// Values already in the project's files count from the first run, before any change is seen.
    @Test func theFirstRunReadsTheProjectsValues() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        await rig.f.store.setSettings(rig.session.projectID, ProjectSettings(panels: ["prs": PanelSettingLayers(shared: PanelSettings(props: ["limit": .number(3)]))]))
        _ = try await opened(rig)
        #expect(seen(rig)?["props"]?["limit"] == .number(3))
    }

    @Test func valuesWaitingForApprovalNeverReachARun() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        await here(["limit": .number(1)], applied: false, rig)
        let tab = try await opened(rig)
        #expect(seen(rig)?["props"]?["limit"] == .number(10))
        try await nextRun(rig, of: tab) { await here(["limit": .number(1)], rig) }
        #expect(seen(rig)?["props"]?["limit"] == .number(1))
    }

    @Test func onlyAChangeOfTheValuesInForceRerunsATab() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        await rig.panels.setOverrides(settings: settings(["prs": ["limit": .number(5)]]))
        await here(["limit": .number(1)], rig)
        _ = try await opened(rig)
        // The host's value the project replaces, and one of no declared prop.
        await rig.panels.setOverrides(settings: settings(["prs": ["limit": .number(6)]]))
        await here(["limit": .number(1), "gone": .bool(true)], rig)
        #expect(await staysFalse(for: .milliseconds(200)) { PanelFake.runs(in: rig.data) > 1 })
    }

    @Test func aSessionsListAndCheckUseItsProjectsValuesAndTheHostsCatalogDoesnt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        await rig.panels.setOverrides(settings: settings(["prs": ["limit": .number(5)]]))
        // Read from the store: no change has to reach the panels first.
        await rig.f.store.setSettings(rig.session.projectID, ProjectSettings(panels: ["prs": PanelSettingLayers(user: PanelSettings(props: ["limit": .number(1)]))]))
        for (request, limit) in [(Request.panelCatalog(PanelCatalogParams()), 5.0), (.panelList(PanelListParams(sessionID: rig.session.id)), 1.0)] {
            guard case .panels(let panels) = await rig.handler.handle(request) else { Issue.record("no list for \(request)"); continue }
            #expect(panels.first?.propValues?["limit"] == .number(limit))
        }
        _ = await rig.handler.handle(.panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs")))
        #expect(seen(rig)?["props"]?["limit"] == .number(1))
    }
}
