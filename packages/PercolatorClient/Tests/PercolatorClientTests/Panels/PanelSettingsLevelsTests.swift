import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1568: a panel's settings edited at one level: the levels offered, what a row shows and what Reset removes there, and the
/// sheet of a tab.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelSettingsLevelsTests {
    typealias P = PanelSettingsPresentation
    let project = Fixtures.project().id
    var here: P.Scope { .hostPanel(in: project) }

    private func panel(_ source: PanelInfo.Source = .host) -> PanelInfo {
        var info = PanelInfo(name: "prs", source: source, folder: "/panels/prs")
        info.propFields = [PanelProp(name: "limit", defaultValue: .number(10))]
        info.refresh = PanelRefreshInfo(every: 60, hidden: .backoff)
        return info
    }

    /// Each level's limit (nil: not set there).
    private func limits(user: Double? = nil, shared: Double? = nil, host: Double? = nil, sharedApplied: Bool = true) -> PanelSettingsValues {
        func props(_ value: Double?) -> PanelSettings? { value.map { PanelSettings(props: ["limit": .number($0)]) } }
        var all = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true)
        all.panelProps = host.map { ["prs": ["limit": .number($0)]] }
        let layers = PanelSettingLayers(user: props(user), userApplied: true, shared: props(shared), sharedApplied: sharedApplied)
        return PanelSettingsValues(host: all, projects: [project: ["prs": layers]])
    }

    private func row(_ level: P.Level, _ settings: PanelSettingsValues, tab: [String: JSONValue]? = nil) -> P.PropRow {
        P.propRows(panel(), scope: here, level: level, settings: settings, tab: tab)[0]
    }

    @Test func theLevelsOfferedFollowThePanelAndTheProject() {
        let git = PanelSettingsValues()
        let plain = PanelSettingsValues(hasProjectFiles: false)
        #expect(P.levels(here, settings: git) == [.user, .shared, .host])
        #expect(P.levels(here, settings: plain) == [.user, .host], "no shared file outside git")
        #expect(P.levels(.project(project), settings: git) == [.user, .shared], "a project's own panel never reads the host's")
        #expect(P.levels(.project(project), settings: plain) == [.user])
        #expect(P.levels(.host, settings: git) == [.host])
        #expect(P.levels(here, settings: git).map(\.id) == [.user, .shared, .host])
        #expect(here.startLevel == .user && P.Scope.project(project).startLevel == .user && P.Scope.host.startLevel == .host)
    }

    @Test func aRowShowsTheValueFromItsLevelDownAndResetsToTheNext() {
        let all = limits(user: 1, shared: 2, host: 3)
        #expect(row(.user, all).value == .number(1) && row(.user, all).inherited == .number(2) && row(.user, all).override == nil)
        #expect(row(.shared, all).value == .number(2) && row(.shared, all).inherited == .number(3))
        #expect(row(.shared, all).override == P.Override(by: .level(.user), value: .number(1)))
        #expect(row(.host, all).value == .number(3) && row(.host, all).inherited == .number(10))
        #expect(row(.host, all).override == P.Override(by: .level(.user), value: .number(1)), "the nearest one is what runs use")
        #expect([P.Level.user, .shared, .host].allSatisfy { row($0, all).isSet && row($0, all).source == $0 })
        // Reset at each level: the value now inherited, and nothing left to reset.
        let reset = limits(shared: 2, host: 3)
        #expect(row(.user, reset).value == .number(2) && row(.user, reset).source == .shared && !row(.user, reset).isSet)
        #expect(row(.shared, limits(user: 1)).value == .number(10) && row(.shared, limits(user: 1)).source == nil)
    }

    @Test func anUnapprovedSharedValueWaitsAndIsNeitherInForceNorAnOverride() {
        let all = limits(shared: 2, host: 3, sharedApplied: false)
        let shared = row(.shared, all)
        #expect(shared.value == .number(3) && shared.source == .host && shared.waiting == .number(2) && shared.isSet)
        #expect(row(.user, all).waiting == .number(2) && !row(.user, all).isSet)
        #expect(row(.host, all).override == nil && row(.host, all).waiting == nil)
        #expect(row(.user, limits(user: 1, shared: 2, sharedApplied: false)).waiting == nil)
    }

    @Test func theTabsOwnPropsBeatEveryLevel() {
        let all = limits(user: 1)
        #expect(row(.user, all, tab: ["limit": .number(7)]).override == P.Override(by: .tab, value: .number(7)))
        #expect(row(.user, all, tab: ["limit": .number(7)]).value == .number(1))
        #expect(row(.host, all, tab: ["other": .number(7)]).override?.by == .level(.user))
    }

    @Test func unusedValuesAreTheEditedLevels() {
        var all = limits()
        all.projects[project]?["prs"]?.shared = PanelSettings(props: ["gone": .number(1)])
        #expect(P.unusedPropValues(panel(), scope: here, level: .user, settings: all).isEmpty)
        #expect(P.unusedPropValues(panel(), scope: here, level: .shared, settings: all).map(\.name) == ["gone"])
    }

    // MARK: The store and the sheet

    private func session(_ panel: String = "prs", props: [String: JSONValue]? = nil) -> Session {
        var session = Fixtures.session("main", in: Fixtures.project())
        session.panelTabs = [PanelTab(id: PanelTabID(host: Fixtures.host, local: "t"), panel: panel, props: props)]
        return session
    }

    private func key(_ session: Session, tab: String = "t") -> PanelTabKey {
        PanelTabKey(session: session.id, tab: PanelTabID(host: Fixtures.host, local: tab))
    }

    private func connected(
        _ session: Session, version: Int = ProtocolVersion.current, answer: @escaping @Sendable (Request) -> Response
    ) async -> (DaemonStore, ScriptedLink) {
        var welcome = Fixtures.welcome(projects: [Fixtures.project()], sessions: [session])
        welcome.protocolVersion = version
        let link = ScriptedLink(welcome: welcome, responder: answer)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: true)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test func eachLevelWritesOnlyItsOwnFile() async throws {
        let (store, link) = await connected(session()) { request in
            if case .projectSetPanelSetting = request { .project(Fixtures.project()) } else { .accepted }
        }
        let model = PanelSettingsModel(store: store, scope: here)
        try await model.setProp("prs", "limit", .number(5), at: .user)
        try await model.setProp("prs", "limit", .number(5), at: .shared)
        try await model.setProp("prs", "limit", .number(5), at: .host)
        try await model.setRefresh("prs", nil, at: .shared)
        #expect(link.intents.filter { if case .projectSetPanelSetting = $0 { true } else if case .hostSetSetting = $0 { true } else { false } } == [
            .projectSetPanelSetting(SetPanelSettingParams(projectID: project, panel: "prs", field: .prop("limit"), user: .json(.number(5)))),
            .projectSetPanelSetting(SetPanelSettingParams(projectID: project, panel: "prs", field: .prop("limit"), shared: .json(.number(5)))),
            .hostSetSetting(HostSettingParams(key: "panels.props.prs.limit", value: .json(.number(5)))),
            .projectSetPanelSetting(SetPanelSettingParams(projectID: project, panel: "prs", field: .refresh, shared: .unset)),
        ])
        await store.stop()
    }

    @Test(arguments: [(232, false), (233, true)])
    func theSheetIsOfferedOnlyWhereTheListTellsTheRefresh(_ version: Int, _ offers: Bool) async {
        let (store, _) = await connected(session(), version: version) { _ in .accepted }
        #expect(store.offersPanelSettings == offers)
        await store.stop()
    }

    @Test(arguments: [PanelInfo.Source.project, .host, .bundled])
    func theSheetReadsThePanelAsTheTabsSessionHasIt(_ source: PanelInfo.Source) async throws {
        let session = session(props: ["limit": .number(7)])
        let listed = panel(source)
        let (store, link) = await connected(session) { request in
            if case .panelList = request { .panels([listed]) } else { .accepted }
        }
        let sheet = try #require(PanelSettingsSheetModel(store: store, key: key(session)))
        #expect(sheet.panel == "prs" && sheet.tabProps == ["limit": .number(7)])
        await sheet.load()
        guard case .loaded(let info, let model) = sheet.phase else { Issue.record("not loaded"); return }
        #expect(info == listed && model.scope == (source == .project ? .project(project) : here))
        #expect(!link.intents.contains { if case .panelCatalog = $0 { true } else { false } }, "the catalog misses a worktree's own panels")
        await store.stop()
    }

    @Test func theSheetListsTheHostsWhoseImagesLoadAndTakesOneBack() async throws {
        let session = session()
        let listed = panel(.host)
        let (store, link) = await connected(session) { request in
            switch request {
            case .panelList: return .panels([listed])
            case .panelView(let target):
                var view = PanelView(sessionID: target.sessionID, tabID: target.tabID)
                view.imageHosts = ["a.example", "b.example"]
                return .panelView(view)
            case .panelSetImageHost(let params) where params.host == "b.example":
                return .failure(ProtocolError(code: .internalError, message: "no"))
            default: return .accepted
            }
        }
        let sheet = try #require(PanelSettingsSheetModel(store: store, key: key(session)))
        await sheet.load()
        #expect(sheet.imageHosts == ["a.example", "b.example"])
        try await sheet.removeImageHost("a.example")
        await #expect(throws: ProtocolError.self) { try await sheet.removeImageHost("b.example") }
        #expect(sheet.imageHosts == ["b.example"])
        #expect(link.intents.contains(.panelSetImageHost(
            PanelImageHostParams(sessionID: session.id, tabID: key(session).tab, host: "a.example", allowed: false))))
        await store.stop()
    }

    @Test(arguments: [true, false]) func aPageTakesBackAHostInItsScope(ofProject: Bool) async throws {
        let (store, link) = await connected(session()) { request in
            switch request {
            case .panelCatalog: .panels([])
            case .panelSetImageHost(let params) where params.host == "kept.example": .failure(ProtocolError(code: .internalError, message: "no"))
            default: .accepted
            }
        }
        let model = PanelSettingsModel(store: store, scope: ofProject ? .project(project) : .host)
        try await model.removeImageHost("prs", "a.example")
        #expect(link.intents.contains(.panelSetImageHost(
            PanelImageHostParams(panel: "prs", projectID: ofProject ? project : nil, host: "a.example", allowed: false))))
        #expect(model.panels == [], "listed again")
        await #expect(throws: ProtocolError.self) { try await model.removeImageHost("prs", "kept.example") }
        #expect(link.intents.count { if case .panelCatalog = $0 { true } else { false } } == (ofProject ? 4 : 2), "listed again after a refusal too")
        await store.stop()
    }

    @Test func aPanelOrTabThatIsGoneSaysSo() async throws {
        let session = session()
        let (store, _) = await connected(session) { request in
            if case .panelList = request { .panels([]) } else { .accepted }
        }
        #expect(PanelSettingsSheetModel(store: store, key: key(session, tab: "closed")) == nil)
        let sheet = try #require(PanelSettingsSheetModel(store: store, key: key(session)))
        await sheet.load()
        guard case .missing = sheet.phase else { Issue.record("not missing"); return }
        await store.stop()
        await sheet.load()
        guard case .failed = sheet.phase else { Issue.record("not failed"); return }
    }
}
