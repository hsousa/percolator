import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// A remote whose daemon presents another key than the pinned one (`changedHostKey` set).
struct ChangedKeyConnector: DaemonConnecting {
    static let expected = Data(repeating: 1, count: 32).base64EncodedString()
    static let actual = Data(repeating: 2, count: 32).base64EncodedString()
    func connect() async throws -> any DaemonLink {
        throw RemoteTrustError.hostKeyMismatch(expected: Self.expected, actual: Self.actual)
    }
}

/// A remote that connects and whose welcome says the daemon has no Full Disk Access.
struct NoAccessConnector: DaemonConnecting {
    final class Link: DaemonLink, Sendable {
        let welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "studio"),
            snapshot: Snapshot(projects: [], sessions: [], fullDiskAccess: false), seq: 0
        )
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation
        init() { (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self) }
        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { continuation.finish() }
    }

    func connect() async throws -> any DaemonLink { Link() }
}

// MARK: - Formatting

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsPaneModelTests {
    typealias F = HostScopeFixtures

    @Test func noRemoteHostsIsTheEmptyState() {
        let model = HostsPaneModel(hosts: F.hosts(), selection: nil)
        #expect(model.isEmpty)
        #expect(model.rows.isEmpty)
        #expect(HostsPaneModel.emptyText == "No other Macs yet. Turn on remote access on the other Mac (the `remote` setting in its config.json), then add it here.")
        #expect(model.loadProblem == nil)
        #expect(model.canAdd)
        // Shown as Markdown once (no second localization lookup): the backticks become inline code.
        #expect(String(HostsPaneModel.emptyMarkdown.characters) == "No other Macs yet. Turn on remote access on the other Mac (the remote setting in its config.json), then add it here.")
    }

    @Test func rowsListTheRemotesButNeverThisMac() throws {
        let hosts = F.hosts()
        try hosts.addHost(name: "Studio", url: F.url("studio"))
        try hosts.addHost(name: "Office", url: F.url("office"))
        let model = HostsPaneModel(hosts: hosts, selection: nil)
        #expect(model.rows.map(\.name) == ["Studio", "Office"])
        #expect(model.rows.map(\.url) == ["wss://studio.example.com/percolator", "wss://office.example.com/percolator"])
        #expect(model.rows.map(\.accessibilityID) == ["hosts-row-Studio", "hosts-row-Office"])
        #expect(model.rows.allSatisfy { $0.status == "Connecting to \($0.name)…" })
        #expect(!model.isEmpty)
    }

    struct StatusCase: Sendable, CustomTestStringConvertible {
        let state: HostStateModel
        let text: String
        var testDescription: String { text }
    }

    nonisolated static let statuses: [StatusCase] = [
        StatusCase(state: .none, text: "Connected"),
        StatusCase(state: .offline(attempt: 0, name: "Studio"), text: "Connecting to Studio…"),
        StatusCase(state: .offline(attempt: 3, name: "Studio"), text: "Studio is offline"),
        StatusCase(state: .awaitingApproval(code: "042137", name: "Studio"), text: "Waiting for approval"),
        StatusCase(state: .hostKeyChanged(name: "Studio"), text: "Host identity changed"),
        StatusCase(state: .versionMismatch(name: "Studio"), text: "Update Percolator on Studio"),
        // Connected, with a warning of its own.
        StatusCase(state: .hostIDConflict(name: "Studio"), text: "Connected"),
    ]

    @Test(arguments: statuses)
    func theStatusTextComesFromTheHostState(_ c: StatusCase) {
        #expect(HostsPaneModel.status(for: c.state) == c.text)
    }

    @Test func reTrustIsOfferedOnlyWhileTheKeyChanged() {
        let changed = HostsPaneModel.row(ref: .remote("h-1"), name: "Studio", url: "wss://s", state: .hostKeyChanged(name: "Studio"), keyChanged: true)
        let offline = HostsPaneModel.row(ref: .remote("h-1"), name: "Studio", url: "wss://s", state: .offline(attempt: 2, name: "Studio"), keyChanged: false)
        #expect(changed.showsRetrust)
        #expect(!offline.showsRetrust)
        let model = HostsPaneModel(rows: [changed], loadProblem: nil, selection: changed.ref)
        #expect(model.showsRetrust)
        #expect(!HostsPaneModel(rows: [offline], loadProblem: nil, selection: offline.ref).showsRetrust)
        // Nothing selected: nothing to re-trust.
        #expect(!HostsPaneModel(rows: [changed], loadProblem: nil, selection: nil).showsRetrust)
    }

    @Test func aRemoteWhoseKeyChangedOffersReTrust() async throws {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(local: F.NeverConnects(), registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))) { _, _ in
            ChangedKeyConnector()
        }
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(await F.eventually { studio.changedHostKey != nil })
        let model = HostsPaneModel(hosts: hosts, selection: studio.ref)
        #expect(model.selected?.showsRetrust == true)
        #expect(model.selected?.status == "Host identity changed")
        await hosts.stopAll()
    }

    @Test func aHostIDConflictWarns() {
        let row = HostsPaneModel.row(ref: .remote("h-1"), name: "Studio", url: "wss://s", state: .hostIDConflict(name: "Studio"), keyChanged: false)
        #expect(row.conflictWarning == "Another host reports the same host id; sessions may be confusing")
        let fine = HostsPaneModel.row(ref: .remote("h-1"), name: "Studio", url: "wss://s", state: .none, keyChanged: false)
        #expect(fine.conflictWarning == nil)
    }

    @Test func aConnectedRemoteWithoutFullDiskAccessWarns() {
        let row = HostsPaneModel.row(ref: .remote("h-1"), name: "Studio", url: "wss://s", state: .none, keyChanged: false, fullDiskAccess: false)
        #expect(row.fullDiskAccessWarning?.contains("Studio") == true)
        #expect(row.fullDiskAccessWarning?.hasPrefix("No Full Disk Access") == true)
        #expect(row.fullDiskAccessWarning?.contains(FullDiskAccessNotice.thisAppName) == true)
        #expect(row.fullDiskAccessWarning?.contains("+") == true)
    }

    @Test func fullDiskAccessGrantedOrUnknownOrOfflineShowsNoWarning() {
        for access: Bool? in [true, nil] {
            let row = HostsPaneModel.row(ref: .remote("h-1"), name: "Studio", url: "wss://s", state: .none, keyChanged: false, fullDiskAccess: access)
            #expect(row.fullDiskAccessWarning == nil)
        }
        let offline = HostsPaneModel.row(ref: .remote("h-1"), name: "Studio", url: "wss://s", state: .offline(attempt: 3, name: "Studio"), keyChanged: false, fullDiskAccess: false)
        #expect(offline.fullDiskAccessWarning == nil)
    }

    @Test func aHostIDConflictIsStillConnectedForFullDiskAccess() {
        let row = HostsPaneModel.row(ref: .remote("h-1"), name: "Studio", url: "wss://s", state: .hostIDConflict(name: "Studio"), keyChanged: false, fullDiskAccess: false)
        #expect(row.fullDiskAccessWarning != nil)
        #expect(row.conflictWarning != nil)
    }

    @Test func aConnectedRemoteReportingNoFullDiskAccessGetsTheWarningRow() async throws {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(local: F.NeverConnects(), registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))) { _, _ in
            NoAccessConnector()
        }
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(await F.eventually { studio.store.fullDiskAccess == false })
        let model = HostsPaneModel(hosts: hosts, selection: nil)
        #expect(model.rows.first?.fullDiskAccessWarning?.contains("Studio") == true)
        await hosts.stopAll()
    }

    @Test func rowsBuiltFromHostsStartWithoutAWarning() throws {
        let hosts = F.hosts()
        try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(HostsPaneModel(hosts: hosts, selection: nil).rows.allSatisfy { $0.fullDiskAccessWarning == nil })
    }

    struct ProblemCase: Sendable, CustomTestStringConvertible {
        let problem: HostRegistryLoadProblem
        let text: String
        let canAdd: Bool
        var testDescription: String { "\(problem)" }
    }

    nonisolated static let problems: [ProblemCase] = [
        ProblemCase(
            problem: .newerVersion(3),
            text: "hosts.json is from a newer version of Percolator, so hosts can't be changed here.", canAdd: false
        ),
        ProblemCase(problem: .unreadable, text: "hosts.json can't be read, so hosts can't be changed here.", canAdd: false),
        ProblemCase(
            problem: .corrupt, text: "hosts.json was damaged and was moved aside; hosts added before aren't listed.",
            canAdd: true
        ),
    ]

    @Test(arguments: problems)
    func aLoadProblemIsShown(_ c: ProblemCase) {
        let model = HostsPaneModel(rows: [], loadProblem: c.problem, selection: nil)
        #expect(model.loadProblem == c.text)
        #expect(model.canAdd == c.canAdd)
    }

    @Test func theRegistrysLoadProblemReachesThePane() throws {
        let file = F.directory().appending(path: "hosts.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let model = HostsPaneModel(hosts: F.hosts(file: file), selection: nil)
        #expect(model.loadProblem == "hosts.json was damaged and was moved aside; hosts added before aren't listed.")
    }

    @Test func theSelectionResolvesToAListedHost() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(HostsPaneModel(hosts: hosts, selection: studio.ref).selected?.name == "Studio")
        #expect(HostsPaneModel(hosts: hosts, selection: .remote("h-gone0000")).selected == nil)
        #expect(HostsPaneModel(hosts: hosts, selection: .local).selected == nil)
        #expect(!HostsPaneModel(hosts: hosts, selection: nil).canEdit)
        #expect(HostsPaneModel(hosts: hosts, selection: studio.ref).canEdit)
    }
}

// MARK: - Remove, re-trust and the edit request

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsPaneFlowTests {
    typealias F = HostScopeFixtures

    @Test func cancellingRemoveKeepsTheHost() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let flow = HostsPaneFlow()
        flow.askRemove(studio)
        #expect(flow.confirmation == .remove(studio.ref, name: "Studio"))
        #expect(flow.confirmation?.title == "Remove Studio?")
        flow.cancel()
        #expect(flow.confirmation == nil)
        #expect(hosts.remotes.count == 1)
    }

    @Test func confirmingRemoveForgetsTheHost() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let flow = HostsPaneFlow()
        flow.askRemove(studio)
        try await flow.confirm(#require(flow.confirmation), hosts: hosts)
        #expect(flow.confirmation == nil)
        #expect(flow.errorMessage == nil)
        #expect(hosts.remotes.isEmpty)
        #expect(hosts.registry.hosts.isEmpty)
    }

    /// #536: a removed host's quarantine switch goes with it.
    @Test func removingAHostForgetsItsQuarantineSwitch() async throws {
        let hosts = F.hosts()
        let defaults = HostEditModelTests.defaults()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let id = try #require(studio.remote?.id)
        FileQuarantineSetting.set(false, for: id, defaults: defaults)
        let flow = HostsPaneFlow(defaults: defaults)
        flow.askRemove(studio)
        try await flow.confirm(#require(flow.confirmation), hosts: hosts)
        #expect(hosts.remotes.isEmpty)
        #expect(defaults.object(forKey: FileQuarantineSetting.storageKey) == nil)
    }

    /// SwiftUI's order on Remove/Re-trust: the dialog sets `isPresented` false (the binding cancels) before the
    /// button's Task runs, so the action must use the confirmation the dialog presented, not `flow.confirmation`.
    @Test func confirmingRemoveAfterTheDialogDismissedStillRemoves() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let flow = HostsPaneFlow()
        flow.askRemove(studio)
        let presented = try #require(flow.confirmation)
        flow.cancel()
        await flow.confirm(presented, hosts: hosts)
        #expect(flow.confirmation == nil)
        #expect(flow.errorMessage == nil)
        #expect(hosts.remotes.isEmpty)
        #expect(hosts.registry.hosts.isEmpty)
    }

    @Test func confirmingReTrustAfterTheDialogDismissedStillReTrusts() async throws {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(local: F.NeverConnects(), registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))) { _, _ in
            ChangedKeyConnector()
        }
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(await F.eventually { studio.changedHostKey != nil })
        let flow = HostsPaneFlow()
        flow.askRetrust(studio)
        let presented = try #require(flow.confirmation)
        flow.cancel()
        await flow.confirm(presented, hosts: hosts)
        #expect(flow.errorMessage == nil)
        #expect(registry.host(studio.remote!.id)?.pinnedHostKey == ChangedKeyConnector.actual)
        await hosts.stopAll()
    }

    @Test func removingAHostAlreadyGoneIsNotAnError() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let flow = HostsPaneFlow()
        flow.askRemove(studio)
        try await hosts.removeHost(studio.remote!.id)
        try await flow.confirm(#require(flow.confirmation), hosts: hosts)
        #expect(flow.errorMessage == nil)
    }

    @Test func removingTheHostAWindowShowsFallsBackToThisMac() async throws {
        let hosts = F.hosts()
        let app = AppModel(options: F.options(), hosts: hosts)
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        app.hostAdded(studio)
        let scene = SceneModel()
        scene.selectHost(studio.ref)
        #expect(app.shownScope(for: scene.selectedHost).store === studio.store)

        let flow = HostsPaneFlow()
        flow.askRemove(studio)
        try await flow.confirm(#require(flow.confirmation), hosts: hosts)
        // What the window's `onChange(of: app.knownHostRefs)` runs.
        scene.reconcile(withHosts: app.knownHostRefs)
        #expect(scene.selectedHost == .local)
        #expect(app.scope(for: studio.ref) == nil)
        #expect(await F.eventually { app.cachedScopeCount == 0 })
    }

    @Test func reTrustAcceptsTheChangedKey() async throws {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(local: F.NeverConnects(), registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))) { _, _ in
            ChangedKeyConnector()
        }
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(await F.eventually { studio.changedHostKey != nil })
        let flow = HostsPaneFlow()
        flow.askRetrust(studio)
        #expect(flow.confirmation == .retrust(studio.ref, name: "Studio"))
        try await flow.confirm(#require(flow.confirmation), hosts: hosts)
        #expect(flow.errorMessage == nil)
        #expect(registry.host(studio.remote!.id)?.pinnedHostKey == ChangedKeyConnector.actual)
        await hosts.stopAll()
    }

    @Test func aFailedReTrustIsShown() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let flow = HostsPaneFlow()
        flow.askRetrust(studio)
        try await flow.confirm(#require(flow.confirmation), hosts: hosts)
        #expect(flow.errorMessage == "The host's key hasn't changed.")
        flow.dismissError()
        #expect(flow.errorMessage == nil)
    }

    @Test func anEditRequestOpensTheHostsTab() throws {
        let hosts = F.hosts()
        let app = AppModel(options: F.options(), hosts: hosts)
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(app.settingsTab == .accounts)
        app.hostToEdit = studio.ref
        #expect(app.settingsTab == .hosts)
    }

    @Test func takingTheEditRequestYieldsTheHostOnce() throws {
        let hosts = F.hosts()
        let app = AppModel(options: F.options(), hosts: hosts)
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        app.hostToEdit = studio.ref
        #expect(app.takeHostToEdit() === studio)
        #expect(app.hostToEdit == nil)
        #expect(app.takeHostToEdit() == nil)
    }

    @Test func anEditRequestForARemovedHostIsDropped() async throws {
        let hosts = F.hosts()
        let app = AppModel(options: F.options(), hosts: hosts)
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        app.hostToEdit = studio.ref
        try await hosts.removeHost(studio.remote!.id)
        #expect(app.takeHostToEdit() == nil)
        #expect(app.hostToEdit == nil)
    }

    @Test func thisMacIsNeverEdited() {
        let app = AppModel(options: F.options(), hosts: F.hosts())
        app.hostToEdit = .local
        #expect(app.takeHostToEdit() == nil)
    }
}

// MARK: - Editing a host

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostEditModelTests {
    typealias F = HostScopeFixtures

    @Test func theFormStartsFromTheHost() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"), headers: ["CF-Access-Client-Id": "abc"])
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        #expect(model.name == "Studio")
        #expect(model.url == "wss://studio.example.com/percolator")
        #expect(model.headers.map(\.name) == ["CF-Access-Client-Id"])
        #expect(model.headers.map(\.value) == ["abc"])
        #expect(model.errorMessage == nil)
    }

    static func defaults() -> UserDefaults {
        let name = "host-edit-tests-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        return suite
    }

    /// #536: the switch starts from this Mac's setting (on by default) and is written only by a successful Save.
    @Test func theQuarantineSwitchStartsOnAndSaveWritesIt() async throws {
        let hosts = F.hosts()
        let defaults = Self.defaults()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let id = try #require(studio.remote?.id)
        let model = HostEditModel(connection: studio, registry: hosts.registry, defaults: defaults)
        #expect(model.quarantinesFiles)

        model.quarantinesFiles = false
        model.url = ""
        #expect(!(await model.save(hosts: hosts)))
        #expect(FileQuarantineSetting.isOn(for: id, defaults: defaults), "a refused save writes nothing")

        model.url = "wss://studio.example.com/percolator"
        #expect(await model.save(hosts: hosts))
        #expect(!FileQuarantineSetting.isOn(for: id, defaults: defaults))
        #expect(!HostEditModel(connection: studio, registry: hosts.registry, defaults: defaults).quarantinesFiles)
    }

    @Test func renamingSaves() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        model.name = "  Studio Mac "
        #expect(await model.save(hosts: hosts))
        #expect(studio.name == "Studio Mac")
        #expect(hosts.registry.host(studio.remote!.id)?.name == "Studio Mac")
    }

    @Test func aNameAnotherHostHasIsRefused() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        try hosts.addHost(name: "Office", url: F.url("office"))
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        model.name = "office"
        #expect(await !model.save(hosts: hosts))
        #expect(model.errorMessage == AddHostModel.Message.duplicateName)
        #expect(studio.name == "Studio")
    }

    @Test func thisMacsNameIsRefused() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        model.name = hosts.local!.name
        #expect(await !model.save(hosts: hosts))
        #expect(model.errorMessage == AddHostModel.Message.reservedName)
    }

    /// #974: emptying the name goes back to the host's own.
    @Test func anEmptiedNameFollowsTheHostAgain() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let id = try #require(studio.remote?.id)
        try hosts.registry.reportName(id, "Claudia")
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        #expect(model.hostName == "Claudia")
        model.name = "  "
        #expect(await model.save(hosts: hosts))
        #expect(studio.name == "Claudia")
        #expect(hosts.registry.host(id)?.followsHostName == true)
    }

    @Test func aRenameWhileTheSheetIsOpenIsNotWrittenBack() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let id = try #require(studio.remote?.id)
        try hosts.registry.update(id, followHostName: true)
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        #expect(model.hostName == nil)
        try hosts.registry.reportName(id, "Claudia")
        model.url = "wss://mini.example.com/percolator"
        #expect(await model.save(hosts: hosts))
        #expect(studio.name == "Claudia")
        #expect(hosts.registry.host(id)?.followsHostName == true)
    }

    @Test func changingOnlyTheCaseOfItsOwnNameIsFine() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        model.name = "STUDIO"
        #expect(await model.save(hosts: hosts))
        #expect(studio.name == "STUDIO")
    }

    @Test func anInvalidURLIsRefused() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        model.url = "https://studio.example.com"
        #expect(await !model.save(hosts: hosts))
        #expect(model.errorMessage == AddHostModel.Message.url)
        #expect(studio.remote?.url == F.url("studio"))
    }

    @Test func aURLAnotherHostUsesIsRefused() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        try hosts.addHost(name: "Office", url: F.url("office"))
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        model.url = F.url("office").absoluteString
        #expect(await !model.save(hosts: hosts))
        #expect(model.errorMessage == "A host with that URL is already added.")
    }

    @Test func aNewURLMovesTheHostToANewConnector() async throws {
        let made = F.Made()
        let hosts = F.hosts(made: made)
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let before = made.value
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        model.url = "wss://studio.example.net/percolator"
        #expect(await model.save(hosts: hosts))
        #expect(studio.remote?.url.absoluteString == "wss://studio.example.net/percolator")
        #expect(made.value == before + 1)
    }

    @Test func savingUnchangedFieldsMakesNoNewConnector() async throws {
        let made = F.Made()
        let hosts = F.hosts(made: made)
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"), headers: ["X-Token": "t"])
        let before = made.value
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        #expect(await model.save(hosts: hosts))
        #expect(made.value == before)
        #expect(try hosts.registry.headers(for: studio.remote!.id) == ["X-Token": "t"])
    }

    /// The routes changed behind the open sheet (the host advertised others): a save that leaves the URL alone never
    /// writes the prefilled one back (nor fails because it is now another route).
    @Test func anUneditedURLIsNotSentEvenWhenTheRoutesChangedMeanwhile() async throws {
        let made = F.Made()
        let hosts = F.hosts(made: made)
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let id = try #require(studio.remote?.id)
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        try hosts.registry.updateRoutes(id, urls: [F.url("studio-2"), F.url("studio")])
        let before = made.value
        model.name = "Studio Mac"
        #expect(await model.save(hosts: hosts))
        #expect(model.errorMessage == nil)
        #expect(hosts.registry.host(id)?.urls == [F.url("studio-2"), F.url("studio")])
        #expect(studio.remote?.url == F.url("studio-2"))
        #expect(made.value == before)
    }

    @Test func headersCanBeReplacedAndCleared() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"), headers: ["X-Token": "t"])
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        model.headers[0].value = "u"
        #expect(await model.save(hosts: hosts))
        #expect(try hosts.registry.headers(for: studio.remote!.id) == ["X-Token": "u"])

        let again = HostEditModel(connection: studio, registry: hosts.registry)
        again.headers.removeAll()
        #expect(await again.save(hosts: hosts))
        #expect(try hosts.registry.headers(for: studio.remote!.id) == [:])
        #expect(studio.remote?.hasHeaderSecrets == false)
    }

    @Test func aDuplicateHeaderIsRefused() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        model.headers = [AddHostModel.Header(name: "X-Token", value: "a"), AddHostModel.Header(name: "x-token", value: "b")]
        #expect(await !model.save(hosts: hosts))
        #expect(model.errorMessage == AddHostModel.Message.duplicateHeader)
    }

    @Test func savingAHostRemovedMeanwhileSaysSo() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = HostEditModel(connection: studio, registry: hosts.registry)
        try await hosts.removeHost(studio.remote!.id)
        model.name = "Studio Mac"
        #expect(await !model.save(hosts: hosts))
        #expect(model.errorMessage == "That host is no longer known.")
    }

    @Test func headersThatCantBeReadAreLeftAloneUnlessReplaced() async throws {
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: secrets)
        let hosts = HostsStore(local: F.NeverConnects(), registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))) { _, _ in
            F.NeverConnects()
        }
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"), headers: ["X-Token": "t"])
        try secrets.delete("headers.\(studio.remote!.id)")
        let model = HostEditModel(connection: studio, registry: registry)
        #expect(model.headers.isEmpty)
        #expect(model.headersNote == HostEditModel.Message.headersUnreadable)
        model.name = "Studio Mac"
        #expect(await model.save(hosts: hosts))
        // Not cleared behind the person's back: the host still claims its (missing) headers.
        #expect(registry.host(studio.remote!.id)?.hasHeaderSecrets == true)
    }
}
