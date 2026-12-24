import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Customize, Compare and Reset to Bundled (#1430) in the client: what is offered, the page and sheet models, the requests.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelCustomizeModelTests {
    typealias P = PanelSettingsPresentation

    private func info(_ customization: PanelCustomization?, source: PanelInfo.Source = .host) -> PanelInfo {
        PanelInfo(
            name: "prs", source: source, folder: "/panels/prs", shadows: source == .host ? .bundled : nil,
            refresh: PanelRefreshInfo(every: 60, hidden: .backoff), customization: customization)
    }

    @Test func eachStateOffersItsActions() {
        #expect(P.bundledActions(nil).isEmpty)
        #expect(P.bundledActions(.bundled) == [.customize])
        #expect(P.bundledActions(.replaced) == [.reset] && P.bundledActions(.customized) == [.reset])
        #expect(P.bundledActions(.outdated) == [.compare, .reset])
        #expect(Set(PanelCustomization.allCases.map(P.bundledNote)).count == PanelCustomization.allCases.count)
        #expect(P.resetTitle("prs").contains("prs"))
    }

    @Test func onlyTheHostsRowSaysTheBundledVersionChanged() {
        let project = ProjectID(host: Fixtures.host, local: "p1")
        #expect(P.caption(info(.outdated), scope: .host, settings: PanelSettingsValues()) == "Replaces the bundled one · Bundled version updated · Every 1 min")
        #expect(P.caption(info(.customized), scope: .host, settings: PanelSettingsValues()) == "Replaces the bundled one · Every 1 min")
        #expect(!P.caption(info(.outdated), scope: .hostPanel(in: project), settings: PanelSettingsValues()).contains(P.outdatedTitle))
    }

    @Test func thePageListsAgainAfterEachChangeAndEachRefusal() async throws {
        var reads = 0
        var refuses = false
        let refusal = ProtocolError(code: .fileExists, message: "there")
        let model = PanelSettingsModel(
            scope: .host, catalog: { reads += 1; return [] }, approve: { _, _ in }, setSetting: { _, _, _, _ in },
            customize: { _ in if refuses { throw refusal }; return self.info(.customized) }, reset: { _ in if refuses { throw refusal } })
        try await model.customize("prs")
        try await model.resetToBundled("prs")
        #expect(reads == 2)
        refuses = true
        await #expect(throws: refusal) { try await model.customize("prs") }
        await #expect(throws: refusal) { try await model.resetToBundled("prs") }
        #expect(reads == 4)
    }

    @Test func keepMineSendsTheVersionShownAndARefusalShowsTheNewerOne() async {
        var version = "v1"
        var kept: [String] = []
        let model = PanelCompareModel(panel: "prs", compare: { PanelComparison(panel: "prs", version: version, files: []) }, keep: { shown in
            guard shown == version else { throw ProtocolError(code: .invalidRequest, message: "changed again") }
            kept.append(shown)
        })
        #expect(await !model.keepMine(), "nothing is shown yet")
        await model.load()
        version = "v2"
        #expect(await !model.keepMine())
        #expect(model.keepError == "changed again" && model.comparison?.version == "v2" && kept.isEmpty)
        #expect(await model.keepMine())
        #expect(model.keepError == nil && kept == ["v2"] && !model.isKeeping)
    }

    @Test func aComparisonThatCannotBeReadSaysWhy() async {
        let model = PanelCompareModel(
            panel: "prs", compare: { throw ProtocolError(code: .panelNotFound, message: "gone") }, keep: { _ in Issue.record("kept nothing shown") })
        await model.load()
        #expect(model.phase == .failed("gone") && model.comparison == nil)
        #expect(await !model.keepMine())
    }

    @Test func theStoreSendsPlainRequests() async throws {
        let copy = info(.customized)
        let comparison = PanelComparison(panel: "prs", version: "v", files: [PanelFileChange(path: "a.js", status: .modified)])
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [], sessions: []), responder: { request in
            switch request {
            case .panelCustomize: .panels([copy])
            case .panelCompare: .panelComparison(comparison)
            default: .accepted
            }
        })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: true)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(try await store.customizePanel("prs") == copy)
        let sheet = PanelCompareModel(store: store, panel: "prs")
        await sheet.load()
        #expect(sheet.comparison == comparison)
        #expect(await sheet.keepMine())
        try await store.resetPanelToBundled("prs")
        #expect(link.intents == [
            .panelCustomize(PanelBundledParams(panel: "prs")), .panelCompare(PanelBundledParams(panel: "prs")),
            .panelKeepCustomized(PanelKeepCustomizedParams(panel: "prs", version: "v")), .panelResetToBundled(PanelBundledParams(panel: "prs")),
        ])
        await store.stop()
    }
}
