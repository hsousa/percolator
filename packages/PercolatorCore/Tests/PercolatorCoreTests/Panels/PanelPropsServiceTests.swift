import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Prop values set in Settings (#1486, ADR 0055) reaching runs: default < Settings < the tab's own, kept apart for host and
/// project panels; a change reruns the open tabs of that panel only; the list and a check use the values in force.
@Suite(.timeLimit(.minutes(1))) struct PanelPropsServiceTests {
    typealias Rig = PanelServiceTests.Rig
    static let manifest = #"{"panelAPI":1,"capabilities":[],"title":"P","run":"./run","props":{"repo":{"default":"x","ask":true},"limit":10}}"#

    private func settings(_ props: [String: [String: JSONValue]]? = nil, projects: [String: PanelOverrides]? = nil) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, projectPanels: projects, panelProps: props)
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

    @Test func anotherPanelsOrAProjectsValuesDontRerunAHostPanel() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(PanelFake.tree("One"), "out.json")
        _ = try await opened(rig)
        let project = rig.session.projectID.local
        await rig.panels.setOverrides(settings: settings(["other": ["limit": .number(5)]], projects: [project: PanelOverrides(props: ["prs": ["limit": .number(1)]])]))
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
        let project = rig.session.projectID.local
        try await nextRun(rig, of: tab) {
            await rig.panels.setOverrides(settings: settings(["prs": ["limit": .number(5)]], projects: [project: PanelOverrides(props: ["prs": ["limit": .number(1)]])]))
        }
        #expect(seen(rig)?["props"]?["limit"] == .number(1))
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
}
