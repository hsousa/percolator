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

    private func settings(
        host: PanelSettings = PanelSettings(), user: [String: PanelSettings] = [:], shared: [String: PanelSettings] = [:], userApplied: Bool = true, sharedApplied: Bool = true
    ) -> PanelSettingsValues {
        var all = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true)
        all.panelRefresh = host.refresh.map { ["prs": $0] }
        all.panelEvery = host.every.map { ["prs": $0] }
        all.panelProps = host.props.map { ["prs": $0] }
        let layers = Set(user.keys).union(shared.keys).map { name in
            (name, PanelSettingLayers(user: user[name], userApplied: userApplied, shared: shared[name], sharedApplied: sharedApplied))
        }
        return PanelSettingsValues(host: all, projects: [project: Dictionary(uniqueKeysWithValues: layers)])
    }

    private var bare: PanelSettingsValues { PanelSettingsValues() }

    @Test func aProjectPageListsItsOwnThenTheHostsAndDimsAReplacedOne() {
        let all = settings(
            user: ["board": PanelSettings(every: 30, props: ["a": .number(1)]), "both": PanelSettings(every: 30), "two": PanelSettings(props: ["a": .number(1)])],
            shared: ["two": PanelSettings(props: ["a": .number(3), "b": .number(2)])])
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
        #expect(P.caption(failed, scope: here, settings: bare) == "Uses This Mac's settings" && P.caption(failed, scope: .host, settings: bare).hasPrefix("Last run failed"))
        // Nothing set, no own panels, and no host list.
        #expect(P.groups([], hostPanels: [info("ci", .host)], scope: .project(project), settings: bare).map { $0.rows.map(\.caption) } == [["Uses This Mac's settings"]])
        #expect(P.groups([], scope: .project(project), settings: bare).isEmpty)
    }

    /// ADR 0058: the person's value, the shared one, the host's, `panel.json`; one that doesn't fit is passed over.
    @Test func aPropShowsTheNearestValueAndResetsToTheNextLayers() {
        var panel = info("prs", .host)
        panel.propFields = ["bad", "limit", "note", "plain", "team"].map { PanelProp(name: $0, defaultValue: .number(10)) }
        let all = settings(
            host: PanelSettings(props: ["limit": .number(5), "note": .number(6), "bad": .number(7), "team": .number(8)]),
            user: ["prs": PanelSettings(props: ["limit": .number(1), "bad": .string("x")])],
            shared: ["prs": PanelSettings(props: ["team": .number(2), "limit": .number(3), "bad": .string("y")])])
        let rows = P.propRows(panel, scope: here, settings: all)
        #expect(rows.map(\.value) == [.number(7), .number(1), .number(6), .number(10), .number(2)])
        #expect(rows.map(\.isSet) == [false, true, false, false, false])
        #expect(rows.map(\.inherited) == [.number(7), .number(3), .number(6), .number(10), .number(2)])
        #expect(rows.map(\.inheritedName) == ["This Mac's", "Shared", "This Mac's", "This Mac's", "Shared"])
        #expect(rows.allSatisfy { $0.waiting == nil })
        #expect(P.unusedPropValues(panel, scope: here, settings: all).map(\.value) == ["x"], "the shared file's isn't the person's to remove here")
        // The host's own page resets to the manifest's, and a project's own panel never reads the host's.
        #expect(P.propRows(panel, scope: .host, settings: all).map(\.inherited) == Array(repeating: .number(10), count: 5))
        let own = P.propRows(panel, scope: .project(project), settings: all)
        #expect(own.map(\.value) == [.number(10), .number(1), .number(10), .number(10), .number(2)])
        #expect(own.map(\.inheritedName) == ["Default", "Shared", "Default", "Default", "Shared"])
    }

    @Test func aValueWaitingForTrustIsShownApartFromTheOneInForce() {
        var panel = info("prs", .host)
        panel.propFields = ["limit", "note"].map { PanelProp(name: $0, defaultValue: .number(10)) }
        let shared = ["prs": PanelSettings(refresh: .paused, props: ["limit": .number(2), "note": .number(3)])]
        let mine = ["prs": PanelSettings(props: ["limit": .number(1)])]
        let one = settings(host: PanelSettings(props: ["note": .number(6)]), user: mine, shared: shared, sharedApplied: false)
        let rows = P.propRows(panel, scope: here, settings: one)
        #expect(rows.map(\.value) == [.number(1), .number(6)])
        #expect(rows.map(\.waiting) == [nil, .number(3)], "nothing to tell where the person's own value is in force")
        #expect(rows.map(\.inheritedName) == ["This Mac's", "This Mac's"])
        #expect(P.waits("prs", scope: here, settings: one) && P.caption(panel, scope: here, settings: one) == "Props need trust · 2 props, refresh set here")
        // The refresh mode needs no trust.
        #expect(P.defaultModeTitle(panel, scope: here, settings: one) == "Shared (pause while hidden)")
        // Both files wait: the nearest one is told, and the person's can still be reset.
        let both = P.propRows(panel, scope: here, settings: settings(user: mine, shared: shared, userApplied: false, sharedApplied: false))
        #expect(both.map(\.value) == [.number(10), .number(10)] && both.map(\.waiting) == [.number(1), .number(3)] && both.map(\.isSet) == [true, false])
        #expect(!P.waits("prs", scope: .host, settings: one) && !P.waits("other", scope: here, settings: one))
        #expect(!P.waits("prs", scope: here, settings: settings(shared: ["prs": PanelSettings(every: 30)], sharedApplied: false)))
    }

    @Test func refreshFollowsTheNextLayerEachOnItsOwn() {
        let panel = info("prs", .host)
        let all = settings(host: PanelSettings(refresh: .always, every: 300), user: ["prs": PanelSettings(refresh: .paused)])
        #expect(P.overrides("prs", in: here, settings: all) == (.paused, nil))
        #expect(P.refreshSummary(panel, scope: here, settings: all) == "Every 5 min while shown")
        #expect(P.defaultModeTitle(panel, scope: here, settings: all) == "This Mac's (keep refreshing while hidden)")
        #expect(P.defaultIntervalTitle(panel, scope: here, settings: all) == "This Mac's (every 5 min)")
        #expect(P.defaultIntervalTitle(info("x", .host, every: nil), scope: here, settings: all) == "This Mac's (none)")
        #expect(P.defaultIntervalTitle(panel, scope: .host, settings: all) == "Default (every 1 min)")
        let shared = settings(host: PanelSettings(refresh: .always, every: 300), shared: ["prs": PanelSettings(every: 30)])
        #expect(P.overrides("prs", in: here, settings: shared) == (nil, nil))
        #expect(P.refreshSummary(panel, scope: here, settings: shared) == "Every 30 s")
        #expect(P.defaultIntervalTitle(panel, scope: here, settings: shared) == "Shared (every 30 s)")
        #expect(P.defaultModeTitle(panel, scope: here, settings: shared) == "This Mac's (keep refreshing while hidden)")
        #expect(P.defaultModeTitle(panel, scope: .project(project), settings: shared) == "Default (slow down while hidden)")
    }

    @Test func aMissingPanelListsOnlyThePersonsValues() {
        let all = settings(
            user: ["gone": PanelSettings(refresh: .paused, props: ["a": .number(1)]), "prs": PanelSettings(every: 30), "own": PanelSettings(every: 30)],
            shared: ["gone": PanelSettings(every: 60), "theirs": PanelSettings(every: 60)])
        let missing = P.missingOverrides([info("prs", .host), info("own", .project)], scope: .project(project), settings: all)
        #expect(missing.map(\.id) == ["gone"] && missing[0].summary == "Pause while hidden, 1 prop" && missing[0].fields == [.refresh, .prop("a")])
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
            approve: { _, _ in }, setSetting: { _, _, _ in })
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
        var projects = [named("website", "p2"), named("percolator", "p1"), named("other", "p3")]
        #expect(P.projectsNote("prs", projects: projects) == nil)
        projects[1].settings = ProjectSettings(panels: ["prs": PanelSettingLayers(shared: PanelSettings(every: 30))])
        #expect(P.projectsNote("prs", projects: projects) == "percolator has its own settings for this panel.")
        projects[0].settings = ProjectSettings(panels: ["prs": PanelSettingLayers(user: PanelSettings(props: ["a": .number(1)]))])
        projects[2].settings = ProjectSettings(panels: ["prs": PanelSettingLayers(user: PanelSettings(props: [:]))])
        let both = P.projectsNote("prs", projects: projects)
        #expect(both?.hasPrefix("percolator ") == true && both?.hasSuffix("website have their own settings for this panel.") == true && both?.contains("other") == false)
        #expect(P.projectsNote("board", projects: projects) == nil)
    }

    @Test(arguments: [(227, false), (228, true)])
    func aProjectsValuesCanBeSetOnlyWhereTheDaemonTakesThem(_ version: Int, _ takes: Bool) async {
        var welcome = Fixtures.welcome(projects: [Fixtures.project()], sessions: [])
        welcome.protocolVersion = version
        let connector = ScriptedConnector()
        connector.enqueue(ScriptedLink(welcome: welcome, responder: { _ in .accepted }))
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: true)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.canSetPanelSettings(in: .project(project)) == takes && store.canSetPanelSettings(in: here) == takes)
        #expect(store.canSetPanelSettings(in: .host))
        await store.stop()
    }

    @Test func onlyTheProjectsListAlsoReadsTheHosts() async {
        let welcome = Fixtures.welcome(projects: [Fixtures.project()], sessions: [])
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
        #expect(page.panels?.map(\.name) == ["own"] && page.hostPanels?.map(\.name) == ["host"] && page.hostFailure == nil)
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
