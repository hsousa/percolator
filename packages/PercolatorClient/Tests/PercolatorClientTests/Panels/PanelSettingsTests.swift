import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Settings > Panels (#1429): the list's groups and captions, the overrides by scope, missing-panel overrides, and the
/// page model's reads, approval and writes.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelSettingsTests {
    typealias P = PanelSettingsPresentation
    let project = ProjectID(host: Fixtures.host, local: "p1")

    private func info(
        _ name: String, _ source: PanelInfo.Source, shadows: PanelInfo.Source? = nil, every: Int? = 60, hidden: PanelRefreshMode = .backoff
    ) -> PanelInfo {
        var info = PanelInfo(name: name, source: source, folder: "/panels/\(name)")
        info.shadows = shadows
        info.refresh = PanelRefreshInfo(every: every, hidden: hidden)
        return info
    }

    private func settings(
        refresh: [String: PanelRefreshMode]? = nil, every: [String: Int]? = nil, projects: [String: PanelOverrides]? = nil
    ) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, panelRefresh: refresh, panelEvery: every, projectPanels: projects)
    }

    @Test func theHostListGroupsBundledAndThisMacAndKeepsAReplacedBundledPanelListed() {
        let panels = [info("prs", .host, shadows: .bundled), info("board", .bundled), info("notes", .host)]
        let groups = P.groups(panels, scope: .host, settings: nil)
        #expect(groups.map(\.title) == ["Bundled", "This Mac"])
        #expect(groups[0].rows.map(\.name) == ["board", "prs"])
        #expect(groups[0].rows[1].caption == "Replaced by This Mac's" && groups[0].rows[1].info == nil)
        #expect(groups[1].rows.map(\.name) == ["notes", "prs"])
        #expect(groups[1].rows[1].caption == "Replaces the bundled one · Every 1 min")
        #expect(P.groups([], scope: .host, settings: nil).isEmpty)
    }

    @Test func aProjectListCaptionsItsStateFirst() {
        var waiting = info("prs", .project, shadows: .host)
        waiting.needsApproval = true
        waiting.approval = PanelApproval(panel: "prs", path: "/p", hash: "h", changed: true)
        var broken = info("bad", .project)
        broken.error = "panel.json is missing"
        var failed = info("ci", .project, every: nil)
        failed.lastRun = PanelLastRun(at: Date(), error: PanelRunError(message: "x", at: Date()))
        let groups = P.groups([waiting, broken, failed], scope: .project(project), settings: nil)
        #expect(groups.map(\.title) == ["This project"])
        #expect(groups[0].rows.map(\.caption) == ["Doesn't load", "Last run failed · No background refresh", "Changed: needs approval · Replaces This Mac's · Every 1 min"])
    }

    @Test func overridesAreReadAndWrittenPerScope() async throws {
        let all = settings(refresh: ["prs": .always], every: ["prs": 300], projects: ["p1": PanelOverrides(refresh: ["prs": .paused], every: ["prs": 30])])
        #expect(P.overrides("prs", in: .host, settings: all) == (.always, 300))
        #expect(P.overrides("prs", in: .project(project), settings: all) == (.paused, 30))
        #expect(P.refreshSummary(info("prs", .host), scope: .host, settings: all) == "Every 5 min")
        #expect(P.refreshSummary(info("prs", .project), scope: .project(project), settings: all) == "Every 30 s while shown")
        #expect(P.refreshSummary(info("prs", .host, every: nil), scope: .host, settings: nil) == "No background refresh")

        var writes: [String] = []
        let model = PanelSettingsModel(
            scope: .project(project), catalog: { [] }, approve: { _, _ in },
            setSetting: { key, value in writes.append("\(key)=\(value)") })
        try await model.setRefresh("prs", .always)
        try await model.setRefresh("prs", nil)
        try await model.setInterval("prs", 90)
        try await model.setInterval("prs", nil)
        #expect(writes == [
            "panels.project.p1.refresh.prs=\(HostSettingValue.string("always"))", "panels.project.p1.refresh.prs=\(HostSettingValue.unset)",
            "panels.project.p1.every.prs=\(HostSettingValue.int(90))", "panels.project.p1.every.prs=\(HostSettingValue.unset)",
        ])
    }

    @Test func overridesOfPanelsNoLongerThereAreListedWithTheKeysThatRemoveThem() async throws {
        let all = settings(
            refresh: ["gone": .paused, "prs": .always], every: ["gone": 120, "old": 30],
            projects: ["p1": PanelOverrides(every: ["left": 60]), "p2": PanelOverrides(every: ["other": 60])])
        let host = P.missingOverrides([info("prs", .host)], scope: .host, settings: all)
        #expect(host.map(\.panel) == ["gone", "old"])
        #expect(host[0].summary == "Pause while hidden, every 2 min")
        #expect(host[0].keys == [HostSettingKey.panelRefresh("gone"), HostSettingKey.panelEvery("gone")])
        let mine = P.missingOverrides([], scope: .project(project), settings: all)
        #expect(mine.map(\.panel) == ["left"] && mine[0].keys == [HostSettingKey.projectPanel(project, .every, "left")])
        #expect(P.missingOverrides([], scope: .host, settings: nil).isEmpty)

        var unset: [String] = []
        let model = PanelSettingsModel(scope: .host, catalog: { [] }, approve: { _, _ in }, setSetting: { key, value in
            if value == .unset { unset.append(key) }
        })
        try await model.remove(host[0])
        #expect(unset == host[0].keys)
    }

    /// #1486: a prop's row shows the value in force; a saved one that no longer fits is listed apart, and written per scope.
    @Test func propsShowTheirValueInForceAndUnusedValuesApart() async throws {
        var panel = info("prs", .host)
        panel.propFields = [
            PanelProp(name: "limit", defaultValue: .number(10)), PanelProp(name: "note", defaultValue: .string("d"), kind: .textarea),
            PanelProp(name: "repo", defaultValue: .string("x"), ask: true),
        ]
        var all = settings(projects: ["p1": PanelOverrides(props: ["prs": ["repo": .string("project")]])])
        all.panelProps = ["prs": ["limit": .string("many"), "note": .string("mine"), "gone": .array([.number(1)]), "a.b": .bool(true)]]

        let rows = P.propRows(panel, scope: .host, settings: all)
        #expect(rows.map(\.id) == ["limit", "note", "repo"])
        #expect(rows.map(\.value) == [.number(10), .string("mine"), .string("x")] && rows.map(\.isSet) == [false, true, false])
        let unused = P.unusedPropValues(panel, scope: .host, settings: all)
        #expect(unused.map(\.id) == ["gone", "limit"] && unused.map(\.value) == ["[1]", "many"])
        #expect(P.propRows(panel, scope: .project(project), settings: all).map(\.value) == [.number(10), .string("d"), .string("project")])
        #expect(P.unusedPropValues(panel, scope: .project(project), settings: all).isEmpty)
        // An older daemon says no props; a broken panel.json leaves nothing to judge by.
        #expect(P.propRows(info("prs", .host), scope: .host, settings: nil).isEmpty)
        var broken = info("prs", .host)
        broken.error = "bad"
        #expect(P.unusedPropValues(broken, scope: .host, settings: all).isEmpty)

        var writes: [String] = []
        for scope in [P.Scope.host, .project(project)] {
            let model = PanelSettingsModel(
                scope: scope, catalog: { [] }, approve: { _, _ in }, setSetting: { key, value in writes.append("\(key)=\(value)") })
            try await model.setProp("prs", "limit", .number(5))
            try await model.setProp("prs", "limit", nil)
        }
        #expect(writes == [
            "panels.props.prs.limit=\(HostSettingValue.json(.number(5)))", "panels.props.prs.limit=\(HostSettingValue.unset)",
            "panels.project.p1.props.prs.limit=\(HostSettingValue.json(.number(5)))", "panels.project.p1.props.prs.limit=\(HostSettingValue.unset)",
        ])
    }

    @Test func aMissingPanelsPropsAreRemovedWithItsOtherOverrides() {
        var all = settings(every: ["gone": 120], projects: ["p1": PanelOverrides(props: ["left": ["x": .bool(true)]])])
        all.panelProps = ["gone": ["b": .number(1), "a": .number(2)], "prs": ["x": .number(1)]]
        let host = P.missingOverrides([info("prs", .host)], scope: .host, settings: all)
        #expect(host.map(\.panel) == ["gone"] && host[0].summary == "Every 2 min, 2 props")
        #expect(host[0].keys == [HostSettingKey.panelEvery("gone"), HostSettingKey.panelProp("gone", "a"), HostSettingKey.panelProp("gone", "b")])
        let mine = P.missingOverrides([], scope: .project(project), settings: all)
        #expect(mine.map(\.summary) == ["1 prop"] && mine[0].keys == [HostSettingKey.projectPanelProp(project, "left", "x")])
    }

    @Test func wordsForIntervalsRunsAndOutput() {
        #expect([5, 30, 60, 90, 300, 3600, 5400, 86_400].map(P.interval) == ["5 s", "30 s", "1 min", "1 min 30 s", "5 min", "1 h", "1 h 30 min", "24 h"])
        #expect(P.intervalChoices(current: 300) == P.intervalPresets)
        #expect(P.intervalChoices(current: 120) == [30, 60, 120, 300, 900, 1800, 3600])
        let now = Date()
        #expect(P.lastRunSummary(nil) == "Hasn't run since Percolator started")
        #expect(P.lastRunSummary(PanelLastRun(at: now, milliseconds: 1500), now: now).hasSuffix("in 1.5 s"))
        let failed = PanelLastRun(at: now, milliseconds: 40, error: PanelRunError(message: "Exited 2", exitCode: 2, at: now), stderr: "boom\n")
        #expect(P.lastRunSummary(failed, now: now).hasPrefix("Failed") && P.lastRunSummary(failed, now: now).hasSuffix("in 40 ms (exit 2)"))
        #expect(P.output(of: failed) == "boom" && P.hasOutput(failed))
        #expect(P.output(of: PanelLastRun(at: now, error: PanelRunError(message: "Timed out", at: now))) == "Timed out")
        #expect(!P.hasOutput(PanelLastRun(at: now)) && !P.hasOutput(nil))
        #expect(P.defaultModeTitle(info("a", .host, hidden: .always), scope: .host, settings: nil) == "Default (keep refreshing while hidden)")
        #expect(P.defaultIntervalTitle(info("a", .host, every: nil), scope: .host, settings: nil) == "Default (none)")
        var titled = info("a", .host)
        titled.title = "  "
        #expect(P.title(of: titled) == "a")
        titled.title = "Pull requests"
        #expect(P.title(of: titled) == "Pull requests")
        let row = P.groups([titled], scope: .host, settings: nil)[0]
        #expect(row.id == .host && row.rows[0].id == "a")
        #expect(P.missingOverrides([], scope: .host, settings: settings(every: ["x": 30]))[0].id == "x")
    }

    @Test func theModelKeepsTheNewestAnswerAndListsAgainAfterAnApproval() async throws {
        var answers: [[PanelInfo]] = [[info("a", .project)], [info("b", .project)]]
        var approved: [String] = []
        let model = PanelSettingsModel(
            scope: .project(project), catalog: { answers.isEmpty ? [] : answers.removeFirst() },
            approve: { panel, hash in approved.append("\(panel)@\(hash)") }, setSetting: { _, _ in })
        await model.load()
        #expect(model.panels?.map(\.name) == ["a"] && model.panel(named: "a") != nil)
        var waiting = info("a", .project)
        waiting.approval = PanelApproval(panel: "a", path: "/p", hash: "h1", changed: false)
        try await model.approve(waiting)
        #expect(approved == ["a@h1"] && model.panels?.map(\.name) == ["b"])
        // Nothing to approve: no request.
        try await model.approve(info("c", .project))
        #expect(approved.count == 1)
    }

    @Test func aRefusedApprovalListsAgainAndAFirstFailureIsShown() async throws {
        var reads = 0
        let model = PanelSettingsModel(
            scope: .project(project),
            catalog: {
                reads += 1
                if reads == 1 { throw ProtocolError(code: .unsupported, message: "old") }
                return []
            },
            approve: { _, _ in throw ProtocolError(code: .panelUntrusted, message: "changed") }, setSetting: { _, _ in })
        await model.load()
        #expect((model.failure as? ProtocolError)?.code == .unsupported && model.panels == nil)
        var waiting = info("a", .project)
        waiting.approval = PanelApproval(panel: "a", path: "/p", hash: "h", changed: false)
        await #expect(throws: ProtocolError.self) { try await model.approve(waiting) }
        #expect(reads == 2 && model.panels == [] && model.failure == nil)
    }

    @Test func theStoreSendsCatalogAndProjectApprovalAsPlainRequests() async throws {
        let projectModel = Fixtures.project()
        let panels = [info("prs", .project)]
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [projectModel], sessions: []), responder: { request in
            switch request {
            case .panelCatalog: .panels(panels)
            default: .accepted
            }
        })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: true)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(try await store.panelCatalog(project: projectModel.id) == panels)
        #expect(try await store.panelCatalog(project: nil) == panels)
        try await store.trustPanel(project: projectModel.id, panel: "prs", hash: "h")
        // The page model over the store: its scope's catalog, approval and override keys.
        var waiting = panels[0]
        waiting.approval = PanelApproval(panel: "prs", path: "/p", hash: "h2", changed: false)
        let projectPage = PanelSettingsModel(store: store, scope: .project(projectModel.id))
        await projectPage.load()
        try await projectPage.approve(waiting)
        try await projectPage.setInterval("prs", 60)
        let hostPage = PanelSettingsModel(store: store, scope: .host)
        await #expect(throws: ProtocolError.self) { try await hostPage.approve(waiting) }
        #expect(link.intents == [
            .panelCatalog(PanelCatalogParams(projectID: projectModel.id)), .panelCatalog(PanelCatalogParams()),
            .panelTrust(PanelTrustParams(projectID: projectModel.id, panel: "prs", hash: "h")),
            // A project page lists the host's panels too (#1516).
            .panelCatalog(PanelCatalogParams(projectID: projectModel.id)), .panelCatalog(PanelCatalogParams()),
            .panelTrust(PanelTrustParams(projectID: projectModel.id, panel: "prs", hash: "h2")),
            .panelCatalog(PanelCatalogParams(projectID: projectModel.id)), .panelCatalog(PanelCatalogParams()),
            .hostSetSetting(HostSettingParams(key: HostSettingKey.projectPanel(projectModel.id, .every, "prs"), value: .int(60))),
            // A refused approval lists again.
            .panelCatalog(PanelCatalogParams()),
        ])
        await store.stop()
    }
}
