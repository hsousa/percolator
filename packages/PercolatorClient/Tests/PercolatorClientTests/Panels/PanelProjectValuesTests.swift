import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1516: host and bundled panels on a project's Panels page, with that project's values over the host's.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelProjectValuesTests {
    typealias P = PanelSettingsPresentation
    let project = ProjectID(host: Fixtures.host, local: "p1")
    var here: P.Scope { .hostPanel(in: project) }

    private func info(_ name: String, _ source: PanelInfo.Source, shadows: PanelInfo.Source? = nil, every: Int? = 60) -> PanelInfo {
        var info = PanelInfo(name: name, source: source, folder: "/panels/\(name)")
        info.shadows = shadows
        info.refresh = PanelRefreshInfo(every: every, hidden: .backoff)
        return info
    }

    private func settings(host: HostPanelOverrides? = nil, own: PanelOverrides = PanelOverrides()) -> HostSettings {
        var own = own
        own.host = host
        return HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, projectPanels: ["p1": own])
    }

    @Test func aProjectPageListsItsOwnThenTheHostsAndDimsAReplacedOne() {
        let all = settings(host: HostPanelOverrides(every: ["board": 30, "both": 30], props: ["board": ["a": .number(1)], "two": ["a": .number(1), "b": .number(2)]]))
        let host = [info("prs", .host), info("board", .bundled), info("two", .bundled), info("both", .host, shadows: .bundled)]
        let groups = P.groups([info("prs", .project, shadows: .host)], hostPanels: host, scope: .project(project), settings: all)
        #expect(groups.map(\.title) == ["This project", "This Mac", "Bundled"])
        #expect(groups[0].rows.map(\.scope) == [.project(project)] && groups[1].rows.map(\.scope) == [here, here])
        #expect(groups[1].rows.map(\.caption) == ["Replaces the bundled one · refresh set here", "Replaced by this project's"])
        #expect(groups[1].rows[0].info != nil && groups[1].rows[1].info == nil)
        #expect(groups[2].rows.map(\.caption) == ["1 prop, refresh set here", "Replaced by This Mac's", "2 props set here"])
        // The host's last run may be another project's: its failure isn't told here.
        var failed = info("ci", .host)
        failed.lastRun = PanelLastRun(at: Date(), error: PanelRunError(message: "no", at: Date()))
        #expect(P.caption(failed, scope: here, settings: nil) == "Uses This Mac's settings" && P.caption(failed, scope: .host, settings: nil).hasPrefix("Last run failed"))
        // Nothing set, no own panels, and a daemon that lists none of the host's.
        #expect(P.groups([], hostPanels: [info("ci", .host)], scope: .project(project), settings: nil).map { $0.rows.map(\.caption) } == [["Uses This Mac's settings"]])
        #expect(P.groups([], scope: .project(project), settings: nil).isEmpty)
    }

    @Test func aPropShowsTheProjectsValueThenTheHostsAndResetsToTheHosts() {
        var panel = info("prs", .host)
        panel.propFields = ["bad", "limit", "note", "plain"].map { PanelProp(name: $0, defaultValue: .number(10)) }
        var all = settings(
            host: HostPanelOverrides(props: ["prs": ["limit": .number(1), "bad": .string("x")]]),
            own: PanelOverrides(props: ["prs": ["note": .number(99)]]))
        all.panelProps = ["prs": ["limit": .number(5), "note": .number(6), "bad": .number(7)]]
        let rows = P.propRows(panel, scope: here, settings: all)
        #expect(rows.map(\.value) == [.number(7), .number(1), .number(6), .number(10)])
        #expect(rows.map(\.isSet) == [false, true, false, false])
        #expect(rows.map(\.inherited) == [.number(7), .number(5), .number(6), .number(10)])
        #expect(P.unusedPropValues(panel, scope: here, settings: all).map(\.name) == ["bad"])
        // The host's own page resets to the manifest's.
        #expect(P.propRows(panel, scope: .host, settings: all).map(\.inherited) == Array(repeating: .number(10), count: 4))
    }

    @Test func refreshFollowsTheHostsEachOnItsOwn() {
        var all = settings(host: HostPanelOverrides(refresh: ["prs": .paused]))
        all.panelEvery = ["prs": 300]
        all.panelRefresh = ["prs": .always]
        let panel = info("prs", .host)
        #expect(P.overrides("prs", in: here, settings: all) == (.paused, nil))
        #expect(P.refreshSummary(panel, scope: here, settings: all) == "Every 5 min while shown")
        #expect(P.defaultModeTitle(panel, scope: here, settings: all) == "This Mac's (keep refreshing while hidden)")
        #expect(P.defaultIntervalTitle(panel, scope: here, settings: all) == "This Mac's (every 5 min)")
        #expect(P.defaultIntervalTitle(info("x", .host, every: nil), scope: here, settings: all) == "This Mac's (none)")
        #expect(P.defaultIntervalTitle(panel, scope: .host, settings: all) == "Default (every 1 min)")
    }

    @Test func writesAndMissingPanelsUseTheProjectsHostKeys() async throws {
        var writes: [String] = []
        let model = PanelSettingsModel(
            scope: here, catalog: { [] }, approve: { _, _ in }, setSetting: { key, value in writes.append("\(key)=\(value)") })
        try await model.setProp("prs", "limit", .number(5))
        try await model.setInterval("prs", 90)
        try await model.setRefresh("prs", nil)
        #expect(writes == [
            "panels.project.p1.host.props.prs.limit=\(HostSettingValue.json(.number(5)))", "panels.project.p1.host.every.prs=\(HostSettingValue.int(90))",
            "panels.project.p1.host.refresh.prs=\(HostSettingValue.unset)",
        ])
        let all = settings(host: HostPanelOverrides(refresh: ["gone": .paused], every: ["prs": 30], props: ["gone": ["a": .number(1)]]), own: PanelOverrides(every: ["gone": 30]))
        let missing = P.missingOverrides([info("prs", .host)], scope: here, settings: all)
        #expect(missing.map(\.summary) == ["Pause while hidden, 1 prop"])
        #expect(missing[0].keys == [HostSettingKey.projectHostPanel(project, .refresh, "gone"), HostSettingKey.projectHostPanelProp(project, "gone", "a")])
        // The project's own missing panel is another row, also when named like the host one's id.
        let own = P.missingOverrides([], scope: .project(project), settings: all)
        #expect(own.map(\.id) == ["gone"] && missing[0].id == "host.gone" && !PanelProp.isValid(name: missing[0].id))
    }

    @Test func aHostListThatFailsLeavesTheProjectsPanelsShown() async {
        @MainActor final class Answers {
            var host: [PanelInfo]?
            var own = "first"
        }
        let answers = Answers()
        let model = PanelSettingsModel(
            scope: .project(project), catalog: { [self] in [info(answers.own, .project)] },
            hostCatalog: {
                guard let host = answers.host else { throw ProtocolError(code: .invalidRequest, message: "down") }
                return host
            },
            approve: { _, _ in }, setSetting: { _, _ in })
        await model.load()
        #expect(model.panels?.map(\.name) == ["first"] && model.failure == nil)
        #expect(model.hostPanels == nil && model.hostFailure != nil)
        answers.host = [info("prs", .host)]
        await model.load()
        #expect(model.hostPanels?.map(\.name) == ["prs"] && model.hostFailure == nil)
        // A later failure keeps the host's last list and still shows the project's newest.
        answers.host = nil
        answers.own = "second"
        await model.load()
        #expect(model.panels?.map(\.name) == ["second"] && model.hostPanels?.map(\.name) == ["prs"] && model.hostFailure == nil)
    }

    @Test func theHostPageNamesTheProjectsWithTheirOwnSettings() {
        func named(_ name: String, _ local: String) -> Project {
            var project = Fixtures.project()
            project.id = ProjectID(host: Fixtures.host, local: local)
            project.name = name
            return project
        }
        let projects = [named("website", "p2"), named("percolator", "p1"), named("other", "p3")]
        var all = settings(host: HostPanelOverrides(every: ["prs": 30]))
        #expect(P.projectsNote("prs", projects: projects, settings: all) == "percolator has its own settings for this panel.")
        all.projectPanels?["p2"] = PanelOverrides(host: HostPanelOverrides(props: ["prs": ["a": .number(1)]]))
        // Its own panel of that name is no reason, nor is a project that is gone.
        all.projectPanels?["p3"] = PanelOverrides(every: ["prs": 30], host: HostPanelOverrides(props: ["prs": [:]]))
        all.projectPanels?["gone"] = PanelOverrides(host: HostPanelOverrides(every: ["prs": 30]))
        let both = P.projectsNote("prs", projects: projects, settings: all)
        #expect(both?.hasPrefix("percolator ") == true && both?.hasSuffix("website have their own settings for this panel.") == true && both?.contains("other") == false)
        #expect(P.projectsNote("board", projects: projects, settings: all) == nil && P.projectsNote("prs", projects: projects, settings: nil) == nil)
    }

    @Test(arguments: [(221, false), (222, true)])
    func anOlderDaemonsProjectPageListsOnlyItsOwn(_ version: Int, _ listsHost: Bool) async {
        var welcome = Fixtures.welcome(projects: [Fixtures.project()], sessions: [])
        welcome.protocolVersion = version
        let link = ScriptedLink(welcome: welcome, responder: { request in
            guard case .panelCatalog(let params) = request else { return .accepted }
            return .panels([PanelInfo(name: params.projectID == nil ? "host" : "own", source: params.projectID == nil ? .host : .project, folder: "/p")])
        })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: true)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        let page = PanelSettingsModel(store: store, scope: .project(Fixtures.project().id))
        await page.load()
        #expect(page.panels?.map(\.name) == ["own"] && page.hostPanels?.map(\.name) == (listsHost ? ["host"] : nil) && page.hostFailure == nil)
        // One panel's page has no use for the host's list.
        let single = PanelSettingsModel(store: store, scope: .project(Fixtures.project().id), listsHostPanels: false)
        await single.load()
        #expect(single.panels?.map(\.name) == ["own"] && single.hostPanels == nil)
        // A host panel's page in the project reads the host's list.
        let detail = PanelSettingsModel(store: store, scope: .hostPanel(in: Fixtures.project().id))
        await detail.load()
        #expect(detail.panels?.map(\.name) == ["host"] && detail.hostPanels == nil)
        await store.stop()
    }
}
