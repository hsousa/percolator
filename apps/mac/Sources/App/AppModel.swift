import AppKit
import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// App-wide state shared by every window: the launch options, every host (`HostsStore`) and each host's `HostScope`
/// (its store, trust, shared sessions and notifications). The LaunchAgent launcher lives here too.
@MainActor @Observable
final class AppModel {
    let options: LaunchOptions
    /// This Mac and the remote hosts, each with its own store and connection loop.
    let hosts: HostsStore
    /// This Mac's scope (its store is never replaced).
    let local: HostScope
    /// This Mac's store: what Settings and the Dock badge act on.
    var store: DaemonStore { local.store }
    /// Remote hosts' scopes, kept in step with `hosts` by `reconcileScopes()` (never from a lookup, so view bodies
    /// reading scopes change nothing). Observed: a scope built for a new host re-renders the windows showing it.
    private var remoteScopes: [HostRef: HostScope] = [:]
    /// The host Settings > Hosts should show for editing (a state view's "Edit…"); Settings > Hosts takes it
    /// (`takeHostToEdit()`). Asking switches Settings to that tab.
    var hostToEdit: HostRef? {
        didSet { if hostToEdit != nil { settingsTab = .hosts } }
    }
    /// The tab the Settings window shows (the host popover's "Manage" asks for Hosts).
    var settingsTab: SettingsTab = .accounts
    /// The provider Settings > Agents scrolls to next (the unavailable-provider banner's Open Settings, #457); the pane
    /// clears it once shown.
    var settingsAgentProvider: ProviderID?

    /// Opens Settings > Agents on `host`, scrolled to `provider` (the banner's Open Settings, the pickers' Set up…, #457).
    func openAgentsSettings(host: HostRef, provider: ProviderID, open: OpenSettingsAction) {
        openAgentsSettings(host: host, provider: provider) { open() }
    }

    /// `openAgentsSettings`, opening the Settings window with `open` (the palette's: it holds no `OpenSettingsAction`).
    func openAgentsSettings(host: HostRef, provider: ProviderID, open: @MainActor () -> Void) {
        settingsHost = host
        settingsAgentProvider = provider
        settingsTab = .agents
        open()
    }
    /// The screen-run notice (#1045) was dismissed or followed: it never shows again (`UserDefaults`
    /// `vm-screen-run-notice-seen`, in memory under tests).
    private(set) var vmScreenRunNoticeSeen = false
    static let vmScreenRunNoticeSeenKey = "vm-screen-run-notice-seen"

    func dismissVMScreenRunNotice() {
        vmScreenRunNoticeSeen = true
        defaults?.set(true, forKey: Self.vmScreenRunNoticeSeenKey)
    }

    /// Settings > Build queue on This Mac, where the VM is set up; opening it answers the notice.
    func openVMImageSettings(open: @MainActor () -> Void) {
        dismissVMScreenRunNotice()
        settingsHost = .local
        settingsTab = .buildQueue
        open()
    }

    /// The host the active main window shows (`RootView` reports it while its window is active): the Settings host
    /// picker starts there when nothing was picked yet.
    var mainWindowHost: HostRef?
    /// The last explicit pick in the Settings host picker (`.local` = This Mac), kept in `UserDefaults` under
    /// `settings-host`. Client-local, never daemon state.
    private var rememberedSettingsHost: HostRef?
    /// Where the pick is kept (`settingsHostDefaults`); nil = only in memory (UI and hosted unit tests).
    @ObservationIgnored private let defaults: UserDefaults?
    static let settingsHostKey = "settings-host"
    /// The host the Settings host panes show (nil = This Mac): the remembered pick while that host is still known,
    /// else the active window's host, else This Mac (`SettingsHostChoice.resolve`). Setting it remembers it.
    var settingsHost: HostRef? {
        get {
            SettingsHostChoice.resolve(
                remembered: rememberedSettingsHost, selected: mainWindowHost, known: hosts.hosts.map(\.ref)
            )
        }
        set {
            let pick = newValue ?? .local
            rememberedSettingsHost = pick
            defaults?.set(pick.rawValue, forKey: Self.settingsHostKey)
        }
    }

    /// The store for the remembered Settings host: the one a test passes, else none under `-UITesting` or a hosted
    /// unit-test run (a pick must not leak into the next UI test or the developer's own Percolator Dev settings), else
    /// the app's standard defaults.
    static func settingsHostDefaults(_ injected: UserDefaults?, options: LaunchOptions) -> UserDefaults? {
        if let injected { return injected }
        return options.isUITesting || options.isUnitTesting ? nil : .standard
    }
    /// File > Add Host… asked for the Add Host sheet; the active window takes it (`takeAddHostRequest()`).
    var addHostRequest = false
    /// What a notification click, a session link or an invitation link asked the windows to show (`PendingRoutes`).
    let routes: PendingRoutes
    /// The browsers that show an issue's session on GitHub (#1709).
    let issueExtensions: IssueExtensions
    /// Each preview tab's language and Wrap Lines (#1172), in `defaults` (memory only under UI and hosted unit tests).
    let previewTextOptions: PreviewTextOptions
    /// An opened invitation URL (`percolator://pair`, `percolator-dev` in Debug); the active window takes it
    /// (`takePendingInvitation()`) and shows Add Host in link mode with it, or Add Host open in Settings does.
    var pendingInvitation: String? { routes.invitation }
    /// Add Host is open in Settings (no window): an opened link goes into that sheet, not a second one in a window.
    var detachedAddHostOpen = false
    /// Opens a main window when none is left. Captured at launch by `SessionCommands` (the menu bar exists with no
    /// window) and again by each `RootView`. Not observed: a commands body sets it.
    @ObservationIgnored var openMainWindow: (@MainActor () -> Void)?
    /// Opens a job window (`openWindow(value:)`, set at launch by `SessionCommands`: `setSlotJobOpener`).
    @ObservationIgnored private var openSlotJobWindow: (@MainActor (SlotJobWindowID) -> Void)?
    /// A job link that came before the opener (`openSlotJob`).
    @ObservationIgnored private var pendingSlotJob: SlotJobWindowID?
    /// Opens `pendingSlotJob` after `setSlotJobOpener` returned (tests await it).
    @ObservationIgnored private(set) var pendingSlotJobOpen: Task<Void, Never>?
    /// Activates the app (tests replace it).
    @ObservationIgnored var activateApp: @MainActor () -> Void = { NSApp.activate() }
    /// Window -> the host and session it shows while it is the active window.
    private let viewing = ViewingWindows()
    /// What each on-screen window shows (#728; not only the active one): each host's store reports its share as
    /// `session.visible`, so those sessions' git summaries refresh first.
    private let onScreen = ViewingWindows()
    var viewingSessions: Set<HostSession> { viewing.all }
    /// The notification kinds every host is asked for (the system's permission for this app).
    let notificationSettings: NotificationSettings
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?
    /// Tells every host whether the person is at this Mac (#1127); nil under UI tests and hosted unit tests.
    @ObservationIgnored private var activityMonitor: MacActivityMonitor?
    /// The system notification centre with this app as its delegate; nil under UI tests and hosted unit tests.
    private(set) var systemNotifications: UserNotificationCenter?
    /// Which of This Mac's pairing requests to prompt for, and in which window.
    private(set) var pairingState = PairingPromptState()
    /// The prompt for This Mac's pending pairing (one per request: a new request gets a fresh one).
    private(set) var pairingModel: PairingPromptModel?
    /// Posts This Mac's pairing requests while the person can't see their prompt.
    let pairingNotifier = PairingNotifier()
    /// Every window's person approval report (#492), by window.
    private(set) var personApprovalWindows: [UUID: PersonApprovalWindow] = [:]
    /// Posts every host's person approvals the person can't see (`PersonApprovalNotices`).
    let personApprovalNotifier = PersonApprovalNotifier()
    /// Whether the app is active (tests replace it).
    @ObservationIgnored var isAppActive: @MainActor () -> Bool = { NSApp.isActive }
    /// Brings the app and a window forward after a notification click; nil: `bringWindowToFront` (tests replace it).
    @ObservationIgnored var bringForward: (@MainActor () -> Void)?
    /// Reads replies aloud, app-wide (one at a time across windows); passed to the transcript through `MessageActionContext`.
    let messageReader: MessageReader
    /// nil under `-SkipDaemonRegistration`.
    let launcher: DaemonLauncher?
    /// What replaces This Mac's daemon: the launcher, or under UI tests with no launcher a stand-in that only records
    /// the request; nil otherwise (nothing to offer).
    let replacer: (any DaemonReplacing)?
    /// A Replace the person confirmed is running (the banner spins and offers nothing meanwhile).
    /// Set only by `replaceDaemon` (tests set it to stand in for one that is running).
    var isReplacing = false
    /// Each window's state copy, restored from after a force-kill (`WindowStateStore`).
    let windows: WindowStateStore
    /// The app is quitting: a window disappearing then was not closed by the person, so its state copy stays.
    private(set) var isTerminating = false
    @ObservationIgnored private var terminationObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var resignObserver: (any NSObjectProtocol)?
    var launchState: DaemonLauncher.State? { launcher?.state }

    /// `service`, `connector`, `hosts`, `replacer` and `launchctl` default to the real LaunchAgent, the daemon's socket,
    /// the hosts in `hosts.json`, `makeReplacer`'s pick and the real `launchctl`; tests pass fakes. A given `hosts`
    /// makes `connector` unused.
    init(
        options: LaunchOptions = LaunchOptions(),
        service: (any ServiceRegistration)? = nil,
        connector: (any DaemonConnecting)? = nil,
        hosts: HostsStore? = nil,
        replacer: (any DaemonReplacing)? = nil,
        launchctl: (@Sendable ([String]) async -> LaunchctlResult)? = nil,
        defaults: UserDefaults? = nil,
        routes: PendingRoutes = PendingRoutes()
    ) {
        self.options = options
        self.routes = routes
        let defaults = Self.settingsHostDefaults(defaults, options: options)
        self.defaults = defaults
        rememberedSettingsHost = defaults?.string(forKey: Self.settingsHostKey).flatMap(HostRef.init(rawValue:))
        vmScreenRunNoticeSeen = defaults?.bool(forKey: Self.vmScreenRunNoticeSeenKey) ?? false
        previewTextOptions = PreviewTextOptions(defaults: defaults)
        messageReader = Self.makeMessageReader(options: options)
        let launcher: DaemonLauncher? = if options.registersDaemon {
            switch (service, launchctl) {
            case let (service?, launchctl?): DaemonLauncher(service: service, launchctl: launchctl)
            case let (service?, nil): DaemonLauncher(service: service)
            case let (nil, launchctl?): DaemonLauncher(launchctl: launchctl)
            case (nil, nil): DaemonLauncher()
            }
        } else {
            nil
        }
        self.launcher = launcher
        let replacer = replacer ?? Self.makeReplacer(launcher: launcher, options: options)
        self.replacer = replacer
        windows = WindowStateStore(file: Self.windowsFile(options: options))
        self.hosts = hosts ?? Self.makeHosts(
            options: options,
            local: connector ?? Self.localConnector(options: options),
            onLocalVersionMismatch: Self.versionMismatchHook(replacer: replacer)
        )
        issueExtensions = Self.makeIssueExtensions(hosts: self.hosts, options: options, defaults: defaults)
        let viewing = self.viewing
        // The real centre only outside UI tests: no permission prompt, and nothing posted (so nothing asked of the
        // hosts), under the harness.
        let postsNotifications = options.connectsToDaemon && !options.isUITesting
        let settings = NotificationSettings(allowed: postsNotifications)
        notificationSettings = settings
        local = HostScope(
            connection: self.hosts.local!, isUITesting: options.isUITesting, viewing: { viewing.viewed(on: .local) },
            kinds: { settings.kinds })
        // The delegate is set at launch, not in `start()` (a window's `.task`): a click on a notification
        // that launched the app arrives right after launch and is lost without one.
        if postsNotifications {
            // Person approvals answer only in the armed sheet here: their notifications carry no actions.
            let center = UserNotificationCenter(answersPersonApprovals: false) { [weak self] action in
                await self?.handleNotification(action)
            }
            systemNotifications = center
            local.notifications.useCenter(center)
            pairingNotifier.useCenter(center)
            personApprovalNotifier.useCenter(center)
            followNotificationPermission(center)
            activityMonitor = MacActivityMonitor()
        }
        followProviders(of: local)
        reconcileScopes()
        followHosts()
        followPairing()
        followPersonApprovals()
        followDockBadge()
        followStartFailure()
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.willTerminate() } }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.willResignActive() } }
    }

    /// The app is quitting: windows that disappear now keep their state copies (the copy is written before this
    /// returns), and reading aloud goes silent at once rather than when the process happens to exit.
    func willTerminate() {
        isTerminating = true
        windows.flushNow()
        messageReader.stop()
    }

    /// Another app comes forward: the debounced window-state copy is written now, in the background (#631).
    func willResignActive() {
        windows.flush()
    }

    /// Which synthesizer reads aloud.
    enum SpeechChoice: Equatable {
        case system
        /// No sound; "speaking" lasts until stopped, or `finishAfter` when given.
        case silent(finishAfter: Duration?)
    }

    /// Real speech normally; silence under UI tests (`-PercolatorSpeechSeconds <n>` ends each reading after n seconds)
    /// and hosted unit tests, so a test run never makes sound.
    static func speechChoice(options: LaunchOptions, defaults: UserDefaults = .standard) -> SpeechChoice {
        if options.isUITesting {
            let seconds = defaults.double(forKey: "PercolatorSpeechSeconds")
            return .silent(finishAfter: seconds > 0 ? .seconds(seconds) : nil)
        }
        return options.isUnitTesting ? .silent(finishAfter: nil) : .system
    }

    static func makeSynthesizer(for choice: SpeechChoice) -> any SpeechSynthesizing {
        switch choice {
        case .system: SystemSpeechSynthesizer()
        case let .silent(finishAfter): SilentSpeechSynthesizer(finishAfter: finishAfter)
        }
    }

    static func makeMessageReader(options: LaunchOptions, defaults: UserDefaults = .standard) -> MessageReader {
        MessageReader(synthesizer: makeSynthesizer(for: speechChoice(options: options, defaults: defaults)))
    }

    /// Set once `start()` has registered and connected; every window asks, only the first one acts.
    private(set) var hasStarted = false
    /// The start of a stopped daemon `start()` asked for (nil when it asked for none); tests wait on it.
    @ObservationIgnored private(set) var daemonStart: Task<Void, Never>?
    /// Watches the network and wakes for the remote links (#842): a silent link is checked and redialled. Not started
    /// under UI tests (no real network events there).
    @ObservationIgnored private var networkWatch: HostsLifecycle?

    /// Registers the agent and connects every host, once per app launch (`launch(delegate:)` calls this).
    func start() {
        guard !hasStarted, options.connectsToDaemon else { return }
        hasStarted = true
        launcher?.ensureRegistered()
        // A daemon the menu bar's Quit Daemon stopped stays loaded but stopped: opening the app starts it.
        if let launcher, launcher.state == .enabled { daemonStart = Task { await launcher.start() } }
        hosts.startAll()
        issueExtensions.start()
        if !options.isUITesting { networkWatch = HostsLifecycle(hosts: hosts, paths: NetworkPathMonitor.paths(), wakes: Self.systemWakes()) }
        for scope in scopes { scope.start() }
        let settings = notificationSettings
        activityMonitor?.start(
            stores: { [weak self] in self?.scopes.map(\.store) ?? [] }, allowed: { settings.permission?.allowsPosting })
    }

    /// One element each time the Mac wakes from sleep.
    static func systemWakes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            nonisolated(unsafe) let observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { _ in continuation.yield() }
            continuation.onTermination = { _ in NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        }
    }

    /// Starts the app and takes the URLs the system opens with it (the early ones first). Called once the app has
    /// finished launching (`SessionCommands`, so it runs with no window restored) and by every window as it starts;
    /// only the first call acts (`start()` and `AppDelegate.attach` are once-only).
    func launch(delegate: AppDelegate) {
        start()
        // Invitation links (`CFBundleURLTypes`) come through the delegate, never opening a window; the active window
        // shows Add Host with one (`pendingInvitation`). Never connects.
        delegate.attach { [weak self] url in self?.openURL(url) }
    }

    // MARK: Hosts

    /// The launcher; under UI tests with no launcher a stand-in that records the request in `home`; else nil.
    static func makeReplacer(
        launcher: DaemonLauncher?, options: LaunchOptions, home: @autoclosure () -> URL = PercolatorHome.root()
    ) -> (any DaemonReplacing)? {
        if let launcher { return launcher }
        return options.isUITesting ? UITestDaemonReplacer(home: home()) : nil
    }

    /// This Mac's store asks this once per mismatch streak: it replaces the daemon only when the policy allows (idle and
    /// older) and a replacer exists, and answers whether it did; otherwise the banner asks the person. Never waits for
    /// the person (`DaemonStore.stop()` waits for it).
    nonisolated static func versionMismatchHook(
        replacer: (any DaemonReplacing)?
    ) -> @Sendable (MismatchInfo) async -> Bool {
        { info in
            guard let replacer, DaemonReplacePolicy.mayReplaceAutomatically(info.details) else { return false }
            await replacer.restart()
            return true
        }
    }

    /// This Mac's socket; each connect also fetches a person ticket when the socket is this build's agent's daemon (#489).
    static func localConnector(options: LaunchOptions) -> SocketConnector {
        let fetch: @Sendable (String) async -> String? = { nonce in await PersonTicketFetcher.fetch(nonce: nonce) }
        return SocketConnector(socket: PercolatorHome.socket(), personTicket: options.fetchesPersonTicket ? fetch : nil)
    }

    /// The real hosts: This Mac over `local`, the remotes in `hosts.json` with this install's identity.
    private static func makeHosts(
        options: LaunchOptions, local: any DaemonConnecting,
        onLocalVersionMismatch: @escaping @Sendable (MismatchInfo) async -> Bool
    ) -> HostsStore {
        let secrets = makeSecretStore(options: options)
        return HostsStore(
            local: local, onLocalVersionMismatch: onLocalVersionMismatch, localAppVersion: AppVersion.main().short,
            registry: HostRegistry(file: registryFile(options: options), secrets: secrets),
            identity: DeviceIdentity(secrets: secrets),
            deviceName: Host.current().localizedName ?? "Mac"
        )
    }

    /// The Keychain, except under UI tests and hosted unit tests (no Keychain prompts, nothing left behind).
    static func makeSecretStore(options: LaunchOptions) -> any SecretStore {
        options.isUITesting || options.isUnitTesting ? InMemorySecretStore() : KeychainSecretStore()
    }

    /// `<home>/hosts.json`. A hosted unit-test run gets a fresh temporary path instead, so it never reads (or moves
    /// aside) the real home's registry.
    static func registryFile(options: LaunchOptions, home: URL = PercolatorHome.root()) -> URL {
        guard options.isUnitTesting else { return home.appending(path: "hosts.json") }
        return FileManager.default.temporaryDirectory
            .appending(path: "percolator-unit-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "hosts.json")
    }

    /// `<home>/windows.json`; a hosted unit-test run gets a fresh temporary path, like `registryFile`.
    static func windowsFile(options: LaunchOptions, home: URL = PercolatorHome.root()) -> URL {
        registryFile(options: options, home: home).deletingLastPathComponent().appending(path: "windows.json")
    }

    /// A notification response (#438): a click shows what it is about, an action answers on its host's store.
    func handleNotification(_ action: NotificationAction) async {
        let responder = ApprovalResponder(
            resolve: { [weak self] ref in self?.scope(for: ref)?.store },
            center: systemNotifications ?? NullNotificationCenter(),
            // A follow-up (#1130) names a remote host; This Mac is nil (its own wording).
            hostName: { [weak self] ref in ref == .local ? nil : self?.hosts.connection(for: ref)?.name })
        switch await responder.perform(action) {
        case .session(let target, let agent)?: showSession(host: target.host, session: target.session, agent: agent)
        case .pairing(let id)?: showPairingPrompt(id)
        case .personApproval(let host)?: showPersonApproval(host: host)
        case nil: break
        }
    }

    /// The scope of `ref`'s host: This Mac for nil or `.local`, nil for a host that isn't known (any more). A pure
    /// lookup (view bodies call it): a host added or moved a moment ago gets its scope when `reconcileScopes()` runs.
    func scope(for ref: HostRef?) -> HostScope? {
        guard let ref, ref != .local else { return local }
        guard let connection = hosts.connection(for: ref), let scope = remoteScopes[ref],
              scope.connection === connection else { return nil }
        return scope
    }

    /// The scope a window that selected `ref` shows: that host's, or This Mac's when it isn't known (any more).
    func shownScope(for ref: HostRef?) -> HostScope { scope(for: ref) ?? local }

    /// Every host a window may select: This Mac and the registry's remotes.
    var knownHostRefs: Set<HostRef> { Set(hosts.hosts.map(\.ref)) }

    /// Every host's scope: This Mac first, then the remotes in the registry's order.
    var scopes: [HostScope] { hosts.hosts.compactMap { scope(for: $0.ref) } }

    #if DEBUG
    /// For tests: remote scopes held right now (a removed host's scope must not linger).
    var cachedScopeCount: Int { remoteScopes.count }
    #endif

    /// Brings the remote scopes in line with `hosts`: a removed host's scope stops and goes, a new host gets one, and a
    /// host whose store was replaced (its URL changed) gets a new one, so its registries never follow a stopped store.
    func reconcileScopes() {
        let remotes = hosts.remotes
        let known = Set(remotes.map(\.ref))
        for (ref, scope) in remoteScopes where !known.contains(ref) {
            scope.stop()
            remoteScopes[ref] = nil
            providerLossTracker.forget(host: ref)
            // A removed host's notifications would open nothing (a click on an unknown host only brings the app
            // forward).
            Task { await scope.notifications.removeAllDelivered() }
        }
        for connection in remotes {
            if let existing = remoteScopes[connection.ref], existing.connection === connection, existing.isCurrent {
                continue
            }
            if let replaced = remoteScopes[connection.ref] {
                replaced.stop()
                // A new store is a new connection: its first list is a baseline, never diffed against the old store's.
                providerLossTracker.forget(host: connection.ref)
            }
            let viewing = self.viewing
            let ref = connection.ref
            let settings = notificationSettings
            let scope = HostScope(
                connection: connection, isUITesting: options.isUITesting, viewing: { viewing.viewed(on: ref) },
                kinds: { settings.kinds })
            if let systemNotifications { scope.notifications.useCenter(systemNotifications) }
            followProviders(of: scope)
            onScreen.report(to: scope.store, on: ref)
            remoteScopes[connection.ref] = scope
            if hasStarted { scope.start() }
            activityMonitor?.adopt(scope.store)
        }
    }

    /// A host was just added (Add Host): its scope is built now rather than a main-actor turn later, so a window that
    /// selects it shows it at once, and it is observed like every other host once the app has started.
    func hostAdded(_ connection: HostConnection) {
        guard hosts.connection(for: connection.ref) === connection else { return }
        reconcileScopes()
    }

    /// One-shot: the host to edit, or nil when none was asked for, it is This Mac, or it was removed meanwhile.
    func takeHostToEdit() -> HostConnection? {
        defer { hostToEdit = nil }
        guard let ref = hostToEdit, ref != .local else { return nil }
        return hosts.connection(for: ref)
    }

    /// One-shot: the first active window to take it presents the sheet.
    func takeAddHostRequest() -> Bool {
        defer { addHostRequest = false }
        return addHostRequest
    }

    /// A URL the system opened with this app: a session (the menu bar helper's rows, an issue extension) or an issue's is
    /// shown in the active window, once its host is known; a malformed one is ignored; anything else goes to Add Host, which shows the
    /// link or why it can't be used (a malformed link or one for the other build). Before This Mac's daemon has
    /// answered (`store.hostID` nil) a session's host is taken as given.
    func openURL(_ url: URL) {
        switch AppURLRoute.parse(url, localHost: store.hostID) {
        case .session(let id):
            // Another Mac can have this one's host id: at once only what This Mac has.
            if store.session(id) != nil {
                _ = routes.takeLink()
                requestSelection(host: .local, session: id)
            } else {
                routes.requestLink(.session(id))
            }
            bringAppForward()
        case .issue(let item):
            routes.requestLink(.issue(item))
            bringAppForward()
        case .simulator(let id, let udid):
            requestSelection(host: .local, session: id, simulator: udid)
            bringAppForward()
        case .slotJob(let job):
            openSlotJob(SlotJobWindowID(host: .local, jobID: job))
        case .queueSimulator(let udid):
            routes.requestQueueSimulator(udid)
            bringAppForward()
        case .openRemote(let remote):
            routes.requestRemote(remote)
            bringAppForward()
        case .addHost(let text):
            routes.offerInvitation(text)
        case .ignored:
            break
        }
    }

    /// Opens (or focuses: `WindowGroup(for:)`) a job's window (#707) and activates the app. Every opener goes through
    /// here (footer queue rows, Recent runs, the helper's `slot-job` link). Before a scene set the opener
    /// (`setSlotJobOpener`) the newest one waits for it.
    func openSlotJob(_ id: SlotJobWindowID) {
        guard let openSlotJobWindow else {
            pendingSlotJob = id
            return
        }
        openSlotJobWindow(id)
        activateApp()
    }

    /// The scene's `openWindow(value:)`; a job waiting for it opens on the next main-actor turn, never inside the caller
    /// (a Commands body: no window opens during a view update).
    func setSlotJobOpener(_ open: @escaping @MainActor (SlotJobWindowID) -> Void) {
        openSlotJobWindow = open
        guard pendingSlotJob != nil, pendingSlotJobOpen == nil else { return }
        pendingSlotJobOpen = Task { [weak self] in
            guard let self else { return }
            pendingSlotJobOpen = nil
            guard let pending = pendingSlotJob else { return }
            pendingSlotJob = nil
            openSlotJob(pending)
        }
    }

    /// One-shot: the first active window (or Add Host in Settings) to take it shows the link.
    func takePendingInvitation() -> String? { routes.takeInvitation() }

    /// A remote link waiting to resolve (#1411) and whether it may now: every host settled, or the wait ran out.
    var pendingRemote: PendingRemote? {
        routes.remote.map { PendingRemote(remote: $0, ready: routes.remoteWaitOver || hosts.hostsSettled) }
    }

    /// One-shot: the remote once it may resolve (`PendingRoutes.takeRemote`).
    func takePendingRemote() -> RemoteRequest? { routes.takeRemote(hostsSettled: hosts.hostsSettled) }

    /// Where a waiting session or issue link leads (#1709); nil: none waits, or its host may still answer.
    var pendingLinkTarget: AppLinkTarget? {
        routes.link.flatMap { hosts.target(of: $0, isSettled: routes.linkWaitOver || hosts.linksSettled) }
    }

    /// One-shot, once it leads somewhere.
    func takePendingLinkTarget() -> AppLinkTarget? {
        guard let target = pendingLinkTarget else { return nil }
        let link = routes.takeLink()
        // This Mac's (or its daemon didn't answer in time), and not listed yet: taken as given, the window shows it once it is.
        if target == .nothing, case .session(let id)? = link, store.hostID.map({ $0 == id.host }) ?? true { return .show(HostSession(host: .local, session: id)) }
        return target
    }

    /// Re-runs `reconcileScopes()` whenever the remotes or one of their stores change, for the app's lifetime.
    private func followHosts() {
        withObservationTracking {
            for connection in hosts.remotes { _ = connection.store }
        } onChange: { [weak self] in
            // Called before the change lands: reconcile once it has.
            Task { @MainActor [weak self] in
                guard let self else { return }
                reconcileScopes()
                followHosts()
            }
        }
    }

    // MARK: Pairing (This Mac only)

    /// This Mac's pending pairing, unless the person set it aside or already decided it here. Remote hosts' pairings
    /// are theirs to prompt for: only the local daemon's is ever shown.
    var pairingPrompt: PairingInfo? { pairingState.visible(store.pendingPairing) }

    /// The prompt `window` shows: only the window that has it (the active one that can present it), whatever host
    /// that window shows.
    func pairingPrompt(for window: UUID) -> PairingPromptModel? {
        guard let info = pairingState.prompt(store.pendingPairing, for: window), let model = pairingModel,
              model.info.id == info.id else { return nil }
        return model
    }

    /// A window reported whether it is active and whether it can present the prompt (no other sheet, alert or dialog).
    func pairingWindowChanged(_ window: UUID, active: Bool, canPresent: Bool = true) {
        pairingState.windowChanged(window, active: active, canPresent: canPresent)
    }

    func pairingWindowClosed(_ window: UUID) { pairingState.windowClosed(window) }
    func dismissPairing(_ id: String) { pairingState.dismiss(id) }
    func reopenPairing(_ id: String) { pairingState.reopen(id) }
    /// The prompt saw its request expire while This Mac was disconnected: hidden for good.
    func pairingLapsed(_ id: String) { pairingState.lapse(id) }

    // MARK: Person approvals (#492, every host)

    /// A window reported what it shows and presents for person approvals.
    func personApprovalWindowChanged(_ window: UUID, _ report: PersonApprovalWindow) {
        if personApprovalWindows[window] != report { personApprovalWindows[window] = report }
    }

    func personApprovalWindowClosed(_ window: UUID) { personApprovalWindows[window] = nil }

    /// The person approvals windows other than `window` present: never presented twice.
    func personApprovalsPresented(besides window: UUID) -> Set<String> {
        Set(personApprovalWindows.compactMap { $0.key == window ? nil : $0.value.presenting })
    }

    /// A person approval notification was clicked: the active window shows its host, whose pending approval it then
    /// presents. A host that is gone only brings the app forward.
    func showPersonApproval(host: HostRef) {
        if scope(for: host) != nil { routes.requestHost(host) }
        bringAppForward()
    }

    var pendingHostSelection: HostRef? { routes.hostSelection }

    /// One-shot: the first active window to take it shows the host (dropped once the host is gone).
    func takePendingHostSelection() -> HostRef? { routes.takeHost { scope(for: $0) != nil } }

    /// Every connected host's pending person approvals, by host. A disconnected host's list is stale until its next
    /// Welcome (which replays what is still pending), so it counts as none.
    var pendingPersonApprovals: [HostRef: [PersonApprovalRequest]] {
        var pending: [HostRef: [PersonApprovalRequest]] = [:]
        for scope in scopes {
            let store = scope.store
            guard case .connected = store.connection, !store.pendingPersonApprovals.isEmpty else { continue }
            pending[scope.ref] = store.pendingPersonApprovals
        }
        return pending
    }

    /// Keeps the person approval notifications in step with every host's pending list and what windows show, for the
    /// app's lifetime.
    private func followPersonApprovals() {
        Task { [weak self] in
            let states = Observations { [weak self] in
                self.map { ($0.pendingPersonApprovals, $0.personApprovalWindows, $0.remoteHostNames) }
            }
            for await state in states {
                guard let self, let (pending, windows, names) = state else { return }
                let visible = PersonApprovalNotices.visibleHosts(
                    windows: windows.values, appActive: isAppActive(), pending: pending)
                await personApprovalNotifier.update(pending: pending, hostNames: names, visible: visible)
            }
        }
    }

    /// Remote hosts' names, by host.
    private var remoteHostNames: [HostRef: String] {
        Dictionary(hosts.remotes.map { ($0.ref, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// Asks for permission once at launch, then re-reads it whenever the app becomes active (the person may have
    /// turned notifications on or off in System Settings): `notificationSettings` follows, and with it every host's
    /// filter.
    private func followNotificationPermission(_ center: UserNotificationCenter) {
        let settings = notificationSettings
        Task { [weak self] in
            settings.update(permission: await center.requestAuthorization())
            self?.activityMonitor?.evaluate()
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                settings.update(permission: await center.permission())
                self?.activityMonitor?.evaluate()
            }
        }
    }

    /// Settings ▸ Notifications' Allow button (#105): the system prompt (once), then the state it leaves.
    func requestNotificationPermission() {
        guard let center = systemNotifications else { return }
        let settings = notificationSettings
        Task { [weak self] in
            settings.update(permission: await center.requestAuthorization())
            self?.activityMonitor?.evaluate()
        }
    }

    /// A pairing notification was clicked: bring a window forward; being the active window, it shows the prompt.
    func showPairingPrompt(_ id: String) {
        reopenPairing(id)
        bringAppForward()
    }

    /// Keeps `pairingModel` and the pairing notification in step with This Mac's pending pairing and with whether a
    /// window can show its prompt, for the app's lifetime.
    private func followPairing() {
        let store = local.store
        Task { [weak self] in
            for await (pending, state) in Observations({ [weak self] in (store.pendingPairing, self?.pairingState) }) {
                guard let self, let state else { return }
                pendingPairingChanged(pending)
                let notify = state.needsNotification(pending, appActive: isAppActive())
                await pairingNotifier.update(pending, notify: notify)
            }
        }
    }

    private func pendingPairingChanged(_ pending: PairingInfo?) {
        guard pending?.id != pairingModel?.info.id else { return }
        pairingModel = pending.map(makePairingModel)
    }

    private func makePairingModel(_ info: PairingInfo) -> PairingPromptModel {
        let store = local.store
        return PairingPromptModel(
            info: info,
            isConnected: { if case .connected = store.connection { true } else { false } },
            approve: { id in try await store.approvePairing(id) },
            deny: { id in try await store.denyPairing(id) },
            decided: { [weak self] id in self?.pairingState.decide(id) }
        )
    }

    // MARK: Windows

    /// A notification was clicked: show its host, session and the agent it is about in the active window (opening one if
    /// every window was closed). A host that is gone (removed since it posted) only brings the app forward.
    func showSession(host: HostRef, session: SessionID, agent: AgentID? = nil) {
        requestSelection(host: host, session: session, agent: agent)
        bringAppForward()
    }

    /// Activates the app and brings a window forward (opening one if every window was closed). `windows` is
    /// `NSApp.windows` (tests pass their own).
    func bringAppForward(windows: [NSWindow]? = nil) {
        if let bringForward { return bringForward() }
        if let openMainWindow { bringWindowToFront(windows: windows, open: openMainWindow) } else { activateApp() }
    }

    #if DEBUG
    /// For tests: whether some window reports it is viewing `session` on `host`.
    func isViewing(host: HostRef, session: SessionID) -> Bool {
        viewingSessions.contains(HostSession(host: host, session: session))
    }
    #endif

    /// A window reports the host, session and agents' tabs it is showing while it is the active window (nil when it isn't, shows
    /// none, or shows a host's state instead: `SceneModel.viewed`). Every host's controller re-reads its own.
    func setViewing(_ window: UUID, _ shown: HostSession?, agents: Set<AgentID>? = nil) {
        viewing.set(window, shown, agents: agents)
        let scopes = self.scopes
        viewingRead = Task { for scope in scopes { await scope.notifications.viewingChanged(scope.store.sessionsByID) } }
    }

    /// A window reports the host and session it shows while it is on screen (not minimized, hidden or fully covered);
    /// nil otherwise. Every host's store gets the sessions and panel tabs shown on it.
    func setOnScreen(_ window: UUID, _ shown: HostSession?, panelTabs: Set<PanelTabID> = []) {
        onScreen.set(window, shown, panelTabs: panelTabs)
        for scope in scopes { onScreen.report(to: scope.store, on: scope.connection.ref) }
    }

    /// The last `setViewing`'s re-read of every host (tests await it to see every host settled).
    @ObservationIgnored private(set) var viewingRead: Task<Void, Never>?

    /// The person confirmed the banner's Replace. Checked again here: the alert may have stayed up while the daemon was
    /// replaced elsewhere, and a matching daemon (or a replace already running) must not be restarted.
    /// Then the store reconnects at once (a new streak, no backoff wait), so the banner doesn't offer Replace again for
    /// a daemon that was just replaced.
    func replaceDaemon() async {
        let store = local.store
        // A daemon waiting for idle agents (#494) may be replaced too: the person chose Restart Now.
        guard let replacer, !isReplacing, store.awaitingReplace || store.mismatchPersists || store.mismatch?.drain != nil else { return }
        isReplacing = true
        defer { isReplacing = false }
        await replacer.restart()
        await store.restart()
    }

    /// How often, and how many times in all, `startDaemon()` asks launchd to start the job before it gives up.
    static let startRetryInterval: Duration = .seconds(1)
    static let startAttempts = 15
    /// Waits between Start Daemon's attempts (tests replace it).
    @ObservationIgnored var startRetrySleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// A Start Daemon is running (the banner spins and offers nothing; a second tap does nothing).
    private(set) var isStartingDaemon = false
    /// The last Start Daemon gave up before This Mac connected: the banner says so and offers it again. Cleared by
    /// the next one and once This Mac connects.
    private(set) var startDaemonFailed = false

    /// The banner's Start Daemon (after the menu bar's Quit Daemon): starts the job, then connects from the first
    /// attempt. The quit daemon may still be winding down (it accepts connections during its 300 ms grace, and its
    /// bounded stop can take seconds), and `launchctl kickstart` without `-k` does nothing to a job that still runs, so
    /// every `startRetryInterval` it looks again, at most `startAttempts` times: while This Mac isn't connected it asks
    /// launchd again (and reconnects a store that is waiting out its backoff). It is done once This Mac stayed connected
    /// across one interval (not the quitting daemon's last moments) or the daemon is another version (the banner's
    /// Replace); otherwise, at the end, `startDaemonFailed`. A second call while one runs does nothing. Without a
    /// launcher (UI tests) it only reconnects.
    func startDaemon() async {
        guard !isStartingDaemon else { return }
        let store = local.store
        guard let launcher else {
            await store.restart()
            return
        }
        isStartingDaemon = true
        startDaemonFailed = false
        defer { isStartingDaemon = false }
        // A new attempt: a broken job may be repaired once more (never again within this attempt's retries).
        launcher.allowRepair()
        await launcher.start()
        await store.restart()
        guard launcher.state == .enabled else { return }
        var wasConnected = false
        for attempt in 1...Self.startAttempts {
            do { try await startRetrySleep(Self.startRetryInterval) } catch { return }
            switch store.connection {
            case .versionMismatch:
                return
            case .connected:
                if wasConnected { return }
                wasConnected = true
            case .connecting, .reconnecting, .blocked, .stopped:
                wasConnected = false
                guard attempt < Self.startAttempts else { break }
                await launcher.start()
                // A registration problem is the banner's to show (it wins over the rest); asking again can't fix it.
                guard launcher.state == .enabled else { return }
                // An attempt in flight is left to finish; a store waiting out its backoff tries again now.
                if store.connection != .connecting { await store.restart() }
            }
        }
        if case .connected = store.connection { return }
        startDaemonFailed = true
    }

    /// Clears `startDaemonFailed`, and a failed job repair (#1242), once This Mac connects, for the app's lifetime.
    private func followStartFailure() {
        let store = local.store
        Task { [weak self] in
            for await connection in Observations({ store.connection }) {
                guard let self else { return }
                if case .connected = connection {
                    startDaemonFailed = false
                    launcher?.daemonConnected()
                }
            }
        }
    }

    /// Sets the Dock badge (tests replace it).
    @ObservationIgnored var setDockBadge: @MainActor (String?) -> Void = { NSApp.dockTile.badgeLabel = $0 }

    /// The Dock badge: how many of This Mac's sessions wait on the person.
    static func dockBadge(for attention: AttentionCounts) -> String? {
        attention.waiting > 0 ? "\(attention.waiting)" : nil
    }

    /// Keeps the Dock badge on `store.attention`, for the app's lifetime (it was the menu bar label's job).
    private func followDockBadge() {
        let store = local.store
        Task { [weak self] in
            for await attention in Observations({ store.attention }) {
                guard let self else { return }
                setDockBadge(Self.dockBadge(for: attention))
            }
        }
    }

    /// Re-reads the agent's status when the app becomes active, so approving in System Settings shows. Never
    /// registers: a person who turned the agent off in Login Items keeps it off.
    func refreshLaunchState() {
        launcher?.refreshStatus()
    }

    /// A host and session a notification or a session link asked to show; the active window takes it.
    var pendingSelection: HostSession? { routes.selection }

    func requestSelection(host: HostRef, session: SessionID, simulator: String? = nil, agent: AgentID? = nil) {
        routes.requestSelection(HostSession(host: host, session: session), simulator: simulator, agent: agent)
    }

    /// One-shot: the first window to take it wins. A host that isn't known (any more) has nothing to show: dropped.
    func takePendingSelection() -> HostSession? { routes.takeSelection { scope(for: $0) != nil } }

    /// A session the palette's Open in New Window asked for (#865): the next window to appear shows it (the active
    /// window would take a `pendingSelection` before the new one exists). One-shot.
    @ObservationIgnored private var newWindowSelection: HostSession?

    /// Opens a window showing `session` on `host`.
    func openInNewWindow(host: HostRef, session: SessionID) {
        // No opener yet (launching): nothing may wait for a window opened later by something else.
        guard let openMainWindow else { return }
        newWindowSelection = HostSession(host: host, session: session)
        openMainWindow()
    }

    /// One-shot, for a window that just appeared; an unknown host's is dropped.
    func takeNewWindowSelection() -> HostSession? {
        defer { newWindowSelection = nil }
        guard let target = newWindowSelection, scope(for: target.host) != nil else { return nil }
        return target
    }

    /// Providers seen going unavailable with projects or live sessions on them (#235), oldest first; the active window
    /// takes the first (`takeProviderLoss()`) and shows the alert.
    private(set) var providerLosses: [ProviderLoss] = []
    @ObservationIgnored private var providerLossTracker = ProviderLossTracker()

    /// A host's provider list changed (`HostScope.onProviders`).
    func providersChanged(on ref: HostRef, providers: [ProviderInfo], projects: [Project], sessions: [Session]) {
        let losses = providerLossTracker.update(host: ref, providers: providers, projects: projects, sessions: sessions)
        if !losses.isEmpty { providerLosses += losses }
    }

    /// One-shot: the oldest queued loss of a host still known; a removed host's are dropped.
    func takeProviderLoss() -> ProviderLoss? {
        providerLosses.removeAll { scope(for: $0.host) == nil }
        return providerLosses.isEmpty ? nil : providerLosses.removeFirst()
    }

    /// A host's next provider list is a new baseline (`HostScope.onProvidersReset`: a new connection or a new store).
    func providersReset(on ref: HostRef) { providerLossTracker.forget(host: ref) }

    /// Every scope reports its provider lists (and each connection's fresh start) here.
    private func followProviders(of scope: HostScope) {
        scope.onProviders = { [weak self] ref, providers, projects, sessions in
            self?.providersChanged(on: ref, providers: providers, projects: projects, sessions: sessions)
        }
        scope.onProvidersReset = { [weak self] ref in self?.providersReset(on: ref) }
    }

    /// Activates the app and shows a window of `windows` (`NSApp.windows` when nil), calling `open` if every window
    /// was closed.
    func bringWindowToFront(windows: [NSWindow]? = nil, open: @MainActor () -> Void) {
        activateApp()
        let windows = windows ?? NSApp.windows
        if let index = WindowCandidate.target(in: windows.map(WindowCandidate.init)) {
            let window = windows[index]
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            open()
        }
    }
}

/// The Settings window's tabs.
enum SettingsTab: Hashable, Sendable, CaseIterable {
    case general, notifications, hosts, agents, accounts, remoteAccess, buildQueue, simulators, panels, sessionNaming
}

/// A remote link waiting in `AppModel.routes` (#1411) and whether a window may resolve it now.
struct PendingRemote: Equatable {
    let remote: RemoteRequest
    let ready: Bool
}
