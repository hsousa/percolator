import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A remote host's names and titles are cleaned (`DeviceName.cleaned`) as they reach the mirror (#534): Welcome,
/// events, answers and notifications. This Mac's store keeps them as sent.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreRemoteNamesTests {
    /// Bidi override, line separator, BEL and a zero-width space: all stripped, leaving "Evil".
    static let hostile = "Ev\u{202E}il\u{2028}\u{0007}\u{200B}"
    static let long = String(repeating: "x", count: 150)
    static let cut = String(repeating: "x", count: DeviceName.maxLength)

    private func connected(
        _ welcome: Welcome, cleans: Bool = true, responder: @escaping @Sendable (Request) -> Response = { _ in .accepted }
    ) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, cleansNames: cleans)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    static func hostileSession(in project: Project) -> Session {
        var session = Fixtures.session("main", in: project)
        session.name = hostile
        session.terminals = [TerminalInfo(id: TerminalID(host: Fixtures.host, local: "t"), name: long, command: nil, cwd: "/", createdAt: .distantPast)]
        session.browserTabs = [BrowserTab(id: BrowserTabID(host: Fixtures.host, local: "b"), url: "https://a.test/", title: hostile)]
        session.agents[0].outcome = SessionOutcome(state: .blocked, summary: hostile, at: .distantPast)
        session.agents[0].name = hostile
        session.agents[0].title = long
        session.closedAgents = [Agent(id: AgentID(host: Fixtures.host, local: "closed"), conversationID: nil, previousConversationIDs: [], name: hostile)]
        session.panelTabs = [PanelTab(id: PanelTabID(host: Fixtures.host, local: "pn"), panel: "prs", title: hostile, badge: PanelBadge(text: hostile))]
        return session
    }

    static func hostileWelcome() -> (Welcome, Project, Session) {
        var project = Fixtures.project()
        project.name = hostile
        let session = hostileSession(in: project)
        let group = SidebarGroup(id: GroupID(host: Fixtures.host, local: "g"), name: hostile, projectIDs: [project.id])
        let account = Account(id: "a", label: hostile, orgName: long, createdAt: .distantPast)
        let welcome = Fixtures.welcome(projects: [project], sessions: [session], accounts: [account], sidebar: SidebarLayout(entries: [.group(group)]))
        return (welcome, project, session)
    }

    private func groupNames(_ store: DaemonStore) -> [String] {
        store.sidebar.entries.compactMap { if case .group(let group) = $0 { group.name } else { nil } }
    }

    /// #1729: a remote's paths are shown as where the name and icon come from.
    @Test func aRemoteProjectsDetectedNameAndIconAreCleaned() async {
        var project = Fixtures.project()
        project.detected = ProjectDetection(
            name: DetectedName(value: Self.hostile, file: "a/\n" + Self.hostile, key: Self.hostile), icon: DetectedIcon(path: String(repeating: "x", count: 2000), kind: .web))
        for cleans in [true, false] {
            let (store, _) = await connected(Fixtures.welcome(projects: [project]), cleans: cleans)
            let shown = store.projects.first?.detected
            #expect(shown == (cleans ? ProjectDetection(
                name: DetectedName(value: "Evil", file: "a/ Evil", key: "Evil"), icon: DetectedIcon(path: String(repeating: "x", count: 512), kind: .web)) : project.detected))
            await store.stop()
        }
    }

    /// #1268: an archive refusal names the children; a remote's names are cleaned before an alert shows them.
    @Test func aRemoteArchiveRefusalsChildNamesAreCleaned() async {
        let (welcome, _, session) = Self.hostileWelcome()
        let child = ArchiveChild(sessionID: session.id, name: Self.hostile, losses: [.uncommitted])
        let refusal = ProtocolError(code: .childrenWouldLoseWork, message: "m", children: [child])
        for cleans in [true, false] {
            let (store, _) = await connected(welcome, cleans: cleans) { _ in .failure(refusal) }
            let error = await #expect(throws: ProtocolError.self) {
                try await store.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
            }
            #expect(error?.children?.map(\.name) == [cleans ? "Evil" : Self.hostile])
            #expect(error?.children?.first?.losses == [.uncommitted] && error?.code == .childrenWouldLoseWork)
            await store.stop()
        }
    }

    @Test func aRemoteWelcomesNamesAreCleaned() async {
        let (welcome, project, session) = Self.hostileWelcome()
        let (store, _) = await connected(welcome)
        #expect(store.projects.map(\.name) == ["Evil"])
        let mirrored = store.session(session.id)
        #expect(mirrored?.name == "Evil")
        #expect(mirrored?.terminals.map(\.name) == [Self.cut])
        #expect(mirrored?.browserTabs?.map(\.title) == ["Evil"])
        // #1419: a panel tab's title and badge are a remote panel program's words on this Mac's tab bar.
        #expect(mirrored?.panelTabs?.map(\.title) == ["Evil"])
        #expect(mirrored?.panelTabs?.map(\.badge?.text) == ["Evil"])
        #expect(mirrored?.outcome?.summary == "Evil")
        #expect(mirrored?.outcome?.state == .blocked)
        #expect(mirrored?.agents.map(\.name) == ["Evil"] && mirrored?.agents.map(\.title) == [Self.cut])
        #expect(mirrored?.closedAgents?.map(\.name) == ["Evil"])
        #expect(groupNames(store) == ["Evil"])
        #expect(store.accounts.map(\.label) == ["Evil"])
        #expect(store.accounts.map(\.orgName) == [Self.cut])
        #expect(store.projects.first?.id == project.id)
        await store.stop()
    }

    @Test func thisMacsStoreKeepsNamesAsSent() async {
        let (welcome, _, session) = Self.hostileWelcome()
        let (store, link) = await connected(welcome, cleans: false)
        #expect(store.projects.map(\.name) == [Self.hostile])
        #expect(store.session(session.id)?.terminals.map(\.name) == [Self.long])
        link.emit(1, .devicesUpdated([Device(id: "d-1", name: Self.hostile, publicKey: "k", addedAt: .distantPast)]))
        await waitUntil { !store.devices.isEmpty }
        #expect(store.devices.map(\.name) == [Self.hostile])
        await store.stop()
    }

    @Test func eventsAreCleaned() async {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        var renamedProject = project
        renamedProject.name = Self.hostile
        link.emit(1, .projectUpserted(renamedProject))
        link.emit(2, .sessionUpserted(Self.hostileSession(in: project)))
        let tab = BrowserTab(id: BrowserTabID(host: Fixtures.host, local: "b"), url: "https://a.test/", title: Self.long)
        link.emit(3, .browserTabState(BrowserTabState(sessionID: session.id, tab: tab)))
        let group = SidebarGroup(id: GroupID(host: Fixtures.host, local: "g"), name: Self.hostile, projectIDs: [project.id])
        link.emit(4, .sidebar(SidebarLayout(entries: [.group(group)])))
        link.emit(5, .accountsUpdated([Account(id: "a", label: Self.hostile, createdAt: .distantPast)]))
        link.emit(6, .devicesUpdated([Device(id: "d-1", name: Self.hostile, publicKey: "k", addedAt: .distantPast)]))
        let pairing = PairingInfo(id: "p", code: "123456", deviceName: Self.hostile, expiresAt: .distantFuture)
        link.emit(7, .pairingRequested(pairing))
        link.emit(8, .remoteStatusUpdated(RemoteStatus(enabled: true, listening: [], connections: 0, pendingPairing: pairing)))
        await waitUntil { store.remoteStatus != nil }
        #expect(store.projects.map(\.name) == ["Evil"])
        #expect(store.session(session.id)?.name == "Evil")
        #expect(store.session(session.id)?.browserTabs?.map(\.title) == [Self.cut])
        #expect(groupNames(store) == ["Evil"])
        #expect(store.accounts.map(\.label) == ["Evil"])
        #expect(store.devices.map(\.name) == ["Evil"])
        #expect(store.pendingPairing?.deviceName == "Evil")
        #expect(store.remoteStatus?.pendingPairing?.deviceName == "Evil")
        await store.stop()
    }

    @Test func answersThatUpdateTheMirrorAreCleaned() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let answer = Self.hostileSession(in: project)
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .session(answer) }
        let renamed = try await store.renameSession(session.id, name: Self.hostile, branch: nil)
        #expect(renamed.name == "Evil")
        #expect(store.session(session.id)?.name == "Evil")
        #expect(store.session(session.id)?.terminals.map(\.name) == [Self.cut])
        await store.stop()
    }

    /// Every answer kind carrying a name, cleaned; others pass unchanged.
    @Test func everyNamedAnswerIsCleaned() {
        var project = Fixtures.project()
        project.name = Self.hostile
        let session = Self.hostileSession(in: project)
        let account = Account(id: "a", label: Self.hostile, createdAt: .distantPast)
        let device = Device(id: "d-1", name: Self.hostile, publicKey: "k", addedAt: .distantPast)
        let pairing = PairingInfo(id: "p", code: "123456", deviceName: Self.hostile, expiresAt: .distantFuture)
        let group = SidebarGroup(id: GroupID(host: Fixtures.host, local: "g"), name: Self.hostile)
        let error = ProtocolError(code: .invalidRequest, message: "m")
        let added = AgentID(host: HostID(rawValue: "h"), local: "added")
        #expect(RemoteNames.clean(.project(project)) == .project(RemoteNames.clean(project)))
        #expect(RemoteNames.clean(.session(session)) == .session(RemoteNames.clean(session)))
        #expect(RemoteNames.clean(.sessionCreated(SessionCreated(session: session, promptError: error, agentID: added)))
            == .sessionCreated(SessionCreated(session: RemoteNames.clean(session), promptError: error, agentID: added)))
        #expect(RemoteNames.clean(.sidebarLayout(SidebarLayout(entries: [.group(group), .project(project.id)])))
            == .sidebarLayout(SidebarLayout(entries: [.group(SidebarGroup(id: group.id, name: "Evil")), .project(project.id)])))
        let space = SidebarSpace(id: SpaceID(host: Fixtures.host, local: "s"), name: Self.hostile, color: .teal)
        #expect(RemoteNames.clean(.sidebarLayout(SidebarLayout(spaces: [space])))
            == .sidebarLayout(SidebarLayout(spaces: [SidebarSpace(id: space.id, name: "Evil", color: .teal)])))
        #expect(RemoteNames.clean(.accounts([account])) == .accounts([RemoteNames.clean(account)]))
        #expect(RemoteNames.clean(.account(account)) == .account(RemoteNames.clean(account)))
        #expect(RemoteNames.clean(.devices([device])) == .devices([RemoteNames.clean(device)]))
        #expect(RemoteNames.clean(.pairing(pairing)) == .pairing(RemoteNames.clean(pairing)))
        let status = RemoteStatus(enabled: true, listening: [], connections: 0, pendingPairing: pairing)
        #expect(RemoteNames.clean(.remoteStatus(status)).remoteStatusPairingName == "Evil")
        #expect(RemoteNames.clean(project).name == "Evil")
        #expect(RemoteNames.clean(account).label == "Evil")
        #expect(RemoteNames.clean(device).name == "Evil")
        #expect(RemoteNames.clean(pairing).deviceName == "Evil")
        #expect(RemoteNames.clean(.accepted) == .accepted)
        #expect(RemoteNames.clean(.usageUpdated([:])) == .usageUpdated([:]))
    }

    @Test func notificationTextIsCleaned() async {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        store.setNotificationFilter(kinds: Set(NotificationKind.allCases), viewing: [])
        await store.notificationsSettled()
        link.notify(HostNotification(
            id: "n", sessionID: session.id, kind: .terminal, terminalID: TerminalID(host: Fixtures.host, local: "t"),
            title: Self.hostile, body: Self.long
        ))
        var got: SessionNotification?
        for await note in store.notificationEvents { got = note; break }
        #expect(got?.title == "Evil")
        #expect(got?.body == Self.cut)
        await store.stop()
    }

    @Test func aCleanedNotificationKeepsItsAgent() {
        let agent = AgentID(host: Fixtures.host, local: "a")
        let note = HostNotification(id: "n", sessionID: SessionID(host: Fixtures.host, local: "s"), kind: .finished, agentID: agent)
        #expect(RemoteNames.clean(note) == note)
    }

    @Test func hostsStoreCleansRemoteStoresOnly() throws {
        let directory = HostFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(local: WaitingConnector(), registry: registry, sleep: SleepGate().sleeper, connectorFactory: ConnectorBox().factory)
        let connection = try hosts.addHost(name: "Studio", url: URL(string: "wss://studio.example.com/percolator")!)
        #expect(connection.store.cleansNames)
        #expect(hosts.local?.store.cleansNames == false)
    }

    /// #1323: simulator service names, effects, device names and entitlement paths from a remote host.
    @Test func simulatorServicesAreCleaned() {
        let service = SimulatorServicesState.Service(id: "siri", name: Self.hostile, effect: Self.hostile, running: true, source: .entitlement,
            entitlement: .init(key: Self.hostile, file: Self.hostile))
        let state = SimulatorServicesState(
            services: [service],
            suggestions: [SimulatorServicesState.Suggestion(id: "siri", entitlement: Self.hostile, file: Self.hostile, feature: Self.hostile)],
            devices: [SimulatorServicesState.Device(udid: "U", name: Self.hostile, booted: true, rebootPending: false)],
            features: [SimulatorServicesState.Feature(id: "siri", name: Self.hostile, supported: true)])
        guard case .simulatorServices(let clean) = RemoteNames.clean(.simulatorServices(state)) else {
            Issue.record("not a services answer")
            return
        }
        #expect(clean.services.map(\.name) == ["Evil"] && clean.services.map(\.effect) == ["Evil"])
        #expect(clean.services.map(\.entitlement) == [.init(key: "Evil", file: "Evil")])
        #expect(clean.devices.map(\.name) == ["Evil"])
        #expect(clean.suggestions.map(\.file) == ["Evil"] && clean.suggestions.map(\.entitlement) == ["Evil"])
        #expect(clean.suggestions.map(\.feature) == ["Evil"] && clean.features?.map(\.name) == ["Evil"])
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, simulatorServices: [service])
        #expect(RemoteNames.clean(settings).simulatorServices?.map(\.name) == ["Evil"])
    }
}

private extension Response {
    var remoteStatusPairingName: String? {
        if case .remoteStatus(let status) = self { status.pendingPairing?.deviceName } else { nil }
    }
}
