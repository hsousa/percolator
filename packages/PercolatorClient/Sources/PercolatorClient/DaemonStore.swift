// swiftlint:disable file_length - the mirror's private session and event state stays in one type
import Foundation
import Observation
import OSLog
import PercolatorProtocol

/// `createSession`'s result: the session always; `promptError` when its first prompt couldn't be started (the session is kept).
public struct CreatedSession: Sendable, Equatable {
    public var session: Session
    public var promptError: ProtocolError?
    /// The agent that got the prompt.
    public var agentID: AgentID?
    public init(session: Session, promptError: ProtocolError? = nil, agentID: AgentID? = nil) {
        self.session = session
        self.promptError = promptError
        self.agentID = agentID ?? session.defaultAgent?.id
    }
}

/// The app's mirror of one daemon's state: the Welcome snapshot plus events, kept current across reconnects.
/// State changes only from a Welcome or an event; an intent's own answer is inserted only if its event hasn't arrived.
/// Conversation and terminal streams are not here: views subscribe to them through `client`.
@MainActor @Observable
public final class DaemonStore { // swiftlint:disable:this type_body_length - each approval kind keeps its pending list + in-flight sets as stored state
    public enum Connection: Equatable, Sendable {
        case connecting
        case connected(daemonVersion: String)
        /// Lost the daemon; `attempt` counts failures since the last good connection. The last state stays visible.
        case reconnecting(attempt: Int)
        /// The daemon speaks another protocol version; `onVersionMismatch` was asked whether to replace it (once per streak).
        case versionMismatch
        /// A failure the person must resolve first (`PermanentConnectError`, e.g. a changed host key): the store stopped
        /// trying; `start()` or `restart()` tries again. `reason` describes `blockingError`.
        case blocked(reason: String)
        /// The daemon announced it is quitting (`daemon.stopping`, not a restart): the store stopped trying; `start()` or
        /// `restart()` connects again.
        case stopped
    }

    public private(set) var connection: Connection = .connecting
    public private(set) var hostID: HostID?
    /// In the daemon's order (`sidebar.projectIDs`): the client never sorts them.
    public private(set) var projects: [Project] = [] {
        didSet {
            projectIndex = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Plan cards name other projects' items (#1132): a renamed, added or removed project changes them.
            if oldValue.map(\.name) != projects.map(\.name) || oldValue.map(\.id) != projects.map(\.id) {
                refreshPendingSpawnPlans()
                refreshLandings()
            }
            let workspaces = Set(projects.compactMap(\.workspaceSessionID))
            if workspaces != workspaceIDs {
                let moved = workspaceIDs.symmetricDifference(workspaces)
                workspaceIDs = workspaces
                applySessions(Dictionary(uniqueKeysWithValues: moved.compactMap { id in sessionStore[id].map { (id, mirrored($0)) } }))
                recountSessions()
            }
        }
    }
    /// The projects' workspaces (ADR 0067): left out of the running and live counts; their layouts lead with Overview.
    @ObservationIgnored private var workspaceIDs: Set<SessionID> = []
    /// `projects` by id, rebuilt with every write (#627).
    @ObservationIgnored private var projectIndex: [ProjectID: Project] = [:]
    /// One project; a reader follows `projects`.
    public func project(_ id: ProjectID) -> Project? {
        _$observationRegistrar.access(self, keyPath: \.projects)
        return projectIndex[id]
    }
    /// The host's effective sidebar layout (#304): from Welcome and the `sidebar` event only (plus `dropProject`'s local
    /// prune). Written through `setSidebar`, which also wakes `sidebarSessions` readers.
    public private(set) var sidebar: SidebarLayout = .empty
    public private(set) var accounts: [Account] = []
    /// Each provider's account new sessions start on when their project names none; a provider with no entry uses its
    /// Default account. Changes only from Welcome or the `accounts.default` event (#221).
    public private(set) var defaultAccountIDs: [ProviderID: AccountID] = [:]
    /// Claude's entry of `defaultAccountIDs` (nil: Default).
    public var defaultAccountID: AccountID? { defaultAccountIDs[.claude] }
    /// Claude usage windows per account (empty until the daemon reports them, or for an older daemon).
    public private(set) var usage: [AccountID: AccountUsage] = [:]
    /// The providers this host knows, available or not (Welcome, then the `providers` event, which replaces the list) (#220).
    public internal(set) var providers: [ProviderInfo] = [] {
        didSet { providerIndex = Dictionary(providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    /// `providers` by id, rebuilt with every write (#627).
    @ObservationIgnored private var providerIndex: [ProviderID: ProviderInfo] = [:]
    /// Whether this host's daemon has Full Disk Access: from Welcome, `host.access` and `checkFullDiskAccess()`'s answer;
    /// nil from a daemon that doesn't report it (older), and until connected.
    public private(set) var fullDiskAccess: Bool?
    /// The host's UI-test VM images (#1045): from Welcome and `vmImage.updated`; nil until the daemon knows something.
    public private(set) var vmImage: VMImageState?
    /// The host's clones into projects (#1726), oldest first: from Welcome and `project.clones`.
    public internal(set) var projectClones: [ProjectClone] = [] {
        didSet { if oldValue != projectClones { tellCloneFollowers() } }
    }
    /// `followClone`'s callers.
    @ObservationIgnored var cloneFollowers: [String: [@MainActor (ProjectClone?) -> Void]] = [:]
    /// Each project's merge queue (#1591): from Welcome and `mergeQueue.updated`; none for a project that never used one.
    public internal(set) var mergeQueues: [ProjectID: ProjectMergeQueue] = [:] {
        didSet { if oldValue != mergeQueues { refreshLandings() } }
    }
    /// What of `mergeQueues` one session shows (`queuedLanding(of:)`, `mergeConsent(for:)`): a queue's change wakes only the
    /// sessions it touched.
    @ObservationIgnored let landingCells = ObservedCells<SessionID, SessionLanding?>(empty: nil)
    @ObservationIgnored let consentCells = ObservedCells<SessionID, PendingMergeConsent?>(empty: nil)
    /// The sessions whose work waits for the person's approval to land (#1604): written only when it changes, so the sidebar
    /// follows it and no other step of a queue.
    public internal(set) var landingApprovals: Set<SessionID> = []
    @ObservationIgnored public let mergeConsentDrafts = MergeConsentDrafts()
    /// Why the host's stored projects aren't in `projects` (#1515): from Welcome; nil when they are, or from an older daemon.
    public private(set) var databaseProblem: DatabaseProblem?
    /// The newest `disk.usageProgress` of each project's scan (#805): events only, reset per link, dropped with the
    /// project. A finished scan's last count stays (`DiskUsageModel` hides `done == total`).
    public private(set) var diskScanProgress: [ProjectID: DiskUsageProgress] = [:]
    /// The daemon counts this connection as an unverified local caller (`Welcome.unverified`, #561): person-only answers
    /// are refused (`personRequired`). Per link; false when not connected.
    public private(set) var isUnverified = false
    /// Build queue and Session naming (#212): Welcome, then `host.settings`; nil until connected or from an older daemon.
    public private(set) var hostSettings: HostSettings?
    /// Told the host's own name on every welcome and `host.settings` that carries one (#974; `HostsStore`).
    @ObservationIgnored var hostNameReported: (@MainActor (String) -> Void)?
    /// The restart/quit the connected daemon waits to make once its agents are idle (#494): Welcome, then `daemon.drain`.
    /// Under a version mismatch see `mismatch?.drain`.
    public private(set) var drain: DaemonDrain?
    /// The models each provider offers on this host; a provider is missing until known. Each `modelCatalog` event
    /// replaces only its provider's list (#220).
    public private(set) var modelCatalogs: [ProviderID: [ModelInfo]] = [:]
    /// Each provider's host slash commands (the catalog probe's, without any project's own); a provider is missing until
    /// known. Each `slashCommands` event replaces only its provider's list (#197, #220).
    public internal(set) var slashCommandsByProvider: [ProviderID: [String]] = [:]
    /// Description and argument hint per provider's slash command (#269); a command with neither is absent. Each `slashCommands`
    /// event replaces its provider's details (none removes the entry); a Welcome replaces all.
    public internal(set) var slashCommandDetailsByProvider: [ProviderID: [SlashCommandDetail]] = [:]
    /// How often each slash command ran on this host, per provider (#824); a provider with none is absent. Each
    /// `slashCommandUsage` event replaces its provider's map (empty removes the entry); a Welcome replaces all.
    public internal(set) var slashCommandUsageByProvider: [ProviderID: [String: SlashCommandUse]] = [:]
    /// The host's watched volumes below `disk.lowSpace` at its latest check (#806); a Welcome and each
    /// `disk.lowSpaceState` replace it. Empty when none, before the daemon's first check, or from an older daemon.
    public internal(set) var lowSpaceVolumes: [DiskLowVolume] = []
    /// The models this host's Claude offers (empty until known).
    public var modelCatalog: [ModelInfo] { modelCatalog(for: .claude) }

    /// What the host says about a provider; nil is Claude, and an id the host doesn't list is `ProviderInfo.unknown`.
    public func providerInfo(for id: ProviderID?) -> ProviderInfo {
        settingsProvider(for: id) ?? .unknown(id ?? .claude)
    }

    /// The entry agent settings are checked against (`AgentSettings.keepingValid(for:)`), as the daemon checks them: the
    /// reported one, nil (Claude's built-in lists) while the provider isn't listed.
    public func settingsProvider(for id: ProviderID?) -> ProviderInfo? {
        _$observationRegistrar.access(self, keyPath: \.providers)
        return providerIndex[id ?? .claude]
    }

    /// The models a provider offers on this host (nil is Claude); empty until known.
    public func modelCatalog(for id: ProviderID?) -> [ModelInfo] { modelCatalogs[id ?? .claude] ?? [] }
    /// Browser sign-ins by account, from `startAccountLogin`'s answer and the `account.loginNeedsCode`/`account.loginResult`
    /// events. Cleared on every (re)connect: a sign-in doesn't survive the daemon, and its events may have been missed.
    public private(set) var accountLogins: [AccountID: AccountLoginState] = [:]
    /// The pairing request waiting for the person, from `pairing.requested` or the connect-time `remote.status` (a client
    /// that connects late never saw the notice). Cleared by the matching `pairing.result`, by approve/deny and on every (re)connect.
    public private(set) var pendingPairing: PairingInfo?
    /// Person-only requests from other local clients waiting for the person (#492, ADR 0005), in arrival order:
    /// `person.approval` appends (by id), `person.approval.resolved` removes, `answerPersonApproval` removes at once
    /// (restored on failure). Reset on every (re)connect: the daemon replays what is pending after the Welcome.
    public internal(set) var pendingPersonApprovals: [PersonApprovalRequest] = []
    /// Person approval ids with an `answerPersonApproval` in flight whose row it removed.
    @ObservationIgnored var answeringPersonApprovals: Set<String> = []
    /// Of those, the ones a `person.approval.resolved` ended meanwhile: a failed answer must not put their row back.
    @ObservationIgnored var personResolvedWhileAnswering: Set<String> = []
    /// Spawn plans waiting for the person (#1069, ADR 0032), oldest first: derived from `Session.plan` of unarchived
    /// sessions (so the Welcome and every upsert keep it), minus the ones `answerSpawnPlan` is answering. Rebuilt only
    /// when a session's plan or archived state changes.
    public internal(set) var pendingSpawnPlans: [PendingSpawnPlan] = []
    /// The projects agents asked for (#1732), oldest first, the ones being added too: derived from `Session.projectRequests`
    /// of unarchived sessions, rebuilt only when those, a name or an archived state change.
    public internal(set) var projectRequests: [PendingProjectRequest] = []
    /// Plan ids with an `answerSpawnPlan` in flight: hidden until the daemon's upsert ends them, shown again on failure.
    @ObservationIgnored var answeringSpawnPlans: Set<String> = []
    /// Devices paired with this daemon (`device.list`, then `devices` events).
    public private(set) var devices: [Device] = [] {
        didSet { devicesRevision &+= 1 }
    }
    /// Called for each removal the mirror applies (`project.removed`, or `removeProject`'s answer): `TrustCenter` drops
    /// the project's status.
    @ObservationIgnored private var projectRemovedHandlers: [@MainActor (ProjectID) -> Void] = []

    /// Runs `handler` with the id of each project the mirror drops.
    public func onProjectRemoved(_ handler: @escaping @MainActor (ProjectID) -> Void) {
        projectRemovedHandlers.append(handler)
    }

    /// Counts changes to `devices`: a `device.list` answer to a read that started before one (a pushed `devices` event,
    /// say, flipping a device's `connected`) is older and must not overwrite it.
    @ObservationIgnored private var devicesRevision = 0
    /// The remote listener's status: the daemon pushes it whole in every `remote.status` event (connections, listening
    /// addresses, bind failures), so nothing polls it; a connect, `refreshRemote()` or `configureRemote(...)` answer also
    /// sets it. `nil` until the first answer or event, and again after a reconnect. Its `pendingPairing` may be stale:
    /// read `pendingPairing`.
    public private(set) var remoteStatus: RemoteStatus? {
        didSet { remoteStatusRevision &+= 1 }
    }
    /// Counts changes to `remoteStatus`: a `remote.status` answer to a read that started before one (a pushed event, say)
    /// is older and must not overwrite it.
    @ObservationIgnored private var remoteStatusRevision = 0
    /// The open invitation (one at a time): from `createInvitation`, `remote.status` (connect, refresh, configure) or
    /// nothing; cleared by its `invitation.result`, a cancel, and a reconnect.
    public private(set) var invitation: Invitation? {
        didSet { invitationRevision &+= 1 }
    }
    /// Counts changes to `invitation`: a status read that started before one must not overwrite it.
    @ObservationIgnored private var invitationRevision = 0
    /// How the last invitation ended (only the open one's result is kept); cleared by `createInvitation`,
    /// `dismissInvitationResult` and a reconnect.
    public private(set) var invitationResult: InvitationResult?
    /// Sessions are not one tracked property: a change to any of them would wake every reader. They live in ignored
    /// storage written only by `applySessions`, which tells the registrar by hand which reads a change touches: the
    /// session's own (`session(_:)`), the whole dictionary (`sessionsByID`, `sessions`: every change), the sidebar's rows
    /// (`sidebarSessions`: only what `SidebarModel` shows, or its order, changed), `attention` (the counts changed) and
    /// the narrow reads (#636: `sessionIDs`, `liveSessionCount`, `agentIDs`, `sessionBadges`, `notificationFacts`,
    /// `archivedSessions`), each only when its value moved.
    @ObservationIgnored private(set) var sessionStore: [SessionID: Session] = [:]
    /// `sessionStore`'s values by creation time, moved only by `applySessions` (#627): reads never sort.
    @ObservationIgnored private(set) var sessionOrder = SessionOrder()
    /// Sessions the write path has compared so far: one per upsert, whatever the fleet's size (#627; tests only).
    @ObservationIgnored private(set) var sessionsDiffed = 0
    /// Each agent's context usage (#630): from its session's upserts and Welcome, then `agent.context`, which moves only
    /// this (a session's stored `Agent.context` lags behind it until the next upsert). Read via `context(ofAgent:)`.
    @ObservationIgnored let agentContexts = ObservedCells<AgentID, ContextUsage?>(empty: nil)
    /// Running (workspaces left out) and waiting counts; changes only when a count does.
    public private(set) var attention = AttentionCounts()
    /// Sessions not archived, workspaces left out; changes only when the count does (#636).
    public private(set) var liveSessionCount = 0
    /// Per-session values behind the narrow reads (#636), moved only by `applySessions`.
    @ObservationIgnored private(set) var projections = SessionProjections()
    /// Seq of the last event applied (or the Welcome's).
    public private(set) var lastSeq: UInt64 = 0
    /// The daemon run `lastSeq` belongs to (`Welcome.epoch`); a different epoch after a reconnect means the daemon
    /// restarted and any remembered seq is meaningless. `nil` before the first Welcome or from a daemon without one.
    public private(set) var epoch: String?
    public private(set) var link: (any DaemonLink)?
    /// +1 for every adopted link (#344): a new link is a new daemon connection, which views no browser tab yet.
    public private(set) var linkGeneration = 0
    /// The replace hook replaced the daemon for this mismatch streak and the daemon still speaks another version, so it
    /// is not retried on its own: another copy of the app probably owns the daemon. Cleared on the next connection and
    /// by `stop()`. Never set while `awaitingReplace`.
    public private(set) var mismatchPersists = false
    /// What the daemon said about the mismatch (its text, and from protocol 26 its version and live work). Set on every
    /// mismatch of a streak, so it reflects the latest counts; cleared by the next connection or `stop()`.
    public private(set) var mismatch: MismatchInfo?
    /// The replace hook declined for this mismatch streak (the daemon has live work, or can't say): the person decides.
    /// Stays set while the mismatch recurs (the store keeps retrying, so a daemon replaced elsewhere is picked up);
    /// cleared on the next connection and by `stop()`. Never set without a hook.
    public private(set) var awaitingReplace = false
    /// Why the store stopped trying, while `connection` is `.blocked`.
    public private(set) var blockingError: (any PermanentConnectError)?

    @ObservationIgnored static let logger = Logger(subsystem: "dev.percolator.client", category: "store")
    /// The host this store's `LinkLog` lines name (#1258): its `HostRef`, set by `HostConnection`.
    @ObservationIgnored public var logName = "unnamed"
    /// Sessions whose topic callers hold, with how many holds; re-sent on every connect (`DaemonStore+Topics.swift`).
    @ObservationIgnored var topicHolds: [SessionID: Int] = [:]
    /// `browser.viewer` streams per tab (#323, `DaemonStore+Browser.swift`; internal for that extension). Not observed.
    @ObservationIgnored var browserViewerStreams: [BrowserTabID: [UUID: BrowserViewerStream]] = [:]
    /// `browser.agentPointer` streams per tab (#1682, `DaemonStore+Browser.swift`). Not observed.
    @ObservationIgnored let browserPointerStreams = TabStreams<BrowserTabTag, BrowserAgentPointer>(buffer: 16)
    /// `browser.sectionAction` streams per tab (#1707, `DaemonStore+Browser.swift`). Not observed.
    @ObservationIgnored let browserSectionStreams = TabStreams<BrowserTabTag, BrowserSectionAction>()
    /// `browser.notes` streams per tab (`DaemonStore+BrowserNotes.swift`). Not observed.
    @ObservationIgnored let browserNotesStreams = TabStreams<BrowserTabTag, BrowserNotes>()
    /// `simulator.notes`, the same (`DaemonStore+SimulatorNotes.swift`).
    @ObservationIgnored let simulatorNotesStreams = TabStreams<SimulatorTabTag, SimulatorNotes>()
    /// `layout.revealed` streams (#67, `DaemonStore+LayoutReveal.swift`). Not observed, not state.
    @ObservationIgnored let layoutRevealFanOut = EventFanOut<LayoutRevealParams>(buffer: 16)
    /// Backs `lowSpaceReports()` (`DaemonStore+LowSpace.swift`, #806).
    @ObservationIgnored let lowSpaceReportFanOut = EventFanOut<DiskLowSpace>(buffer: 8)
    /// Backs `simulatorHighCPUReports()` (`DaemonStore+LowSpace.swift`, #1573).
    @ObservationIgnored let highCPUReportFanOut = EventFanOut<SimulatorHighCPU>(buffer: 8)
    /// Backs `panelViews()` (`DaemonStore+Panels.swift`, #1416).
    @ObservationIgnored let panelViewFanOut = EventFanOut<PanelView>(buffer: 64)
    /// Each session's topic requests in flight, chained so they reach the daemon in order.
    @ObservationIgnored var topicTails: [SessionID: Task<Void, Never>] = [:]
    /// False for a daemon that gates no stream on a topic (This Mac's): holds are counted, nothing is sent.
    @ObservationIgnored let joinsTopics: Bool
    /// A remote host's store (#534): names and titles from its Welcome, events, answers and notifications are cleaned
    /// (`RemoteNames`) before they reach the mirror.
    @ObservationIgnored let cleansNames: Bool
    @ObservationIgnored var notifications = NotificationSync()
    /// This phone's push registration with the host (`DaemonStore+Push.swift`, #1128).
    @ObservationIgnored var push = PushSync()
    @ObservationIgnored var activity = ActivitySync()
    /// What the host made of the last `push.register`/`push.unregister` (`DaemonStore+Push.swift`).
    public internal(set) var pushState: PushHostState = .off
    /// The sessions this app shows on this host (`session.visible`, #728).
    @ObservationIgnored var visibility = VisibilitySync()
    /// Backs `notificationEvents` (`DaemonStore+Notifications.swift`, #177); finished by `close()` or deinit.
    @ObservationIgnored let notificationStream = AsyncStream.makeStream(of: SessionNotification.self, bufferingPolicy: .bufferingNewest(64))
    @ObservationIgnored private let connector: any DaemonConnecting
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void
    /// How long a link must stay up before its end resets the reconnect backoff.
    @ObservationIgnored private let stableAfter: Duration
    @ObservationIgnored private let now: @Sendable () -> ContinuousClock.Instant
    /// Asked once per mismatch streak; answers whether it replaced the daemon.
    @ObservationIgnored private let onVersionMismatch: (@Sendable (MismatchInfo) async -> Bool)?
    /// A replace hook is set: the local app's store (not a remote host's, not the menu bar helper's).
    var onVersionMismatchIsSet: Bool { onVersionMismatch != nil }
    /// How long the connect-time `refreshRemote()` may take before it is abandoned (event consumption goes on).
    @ObservationIgnored private let remoteRefreshTimeout: Duration
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The loop's current backoff sleep (`reconnectNow()` cancels it to redial at once).
    @ObservationIgnored private var backoffNap: Task<Void, any Error>?
    /// `checkLink()` found the link dead: the redial after it skips its backoff (once; cleared by `adopt` and `stop()`).
    @ObservationIgnored private var skipNextBackoff = false
    /// A `checkLink()` is in flight (a second one returns at once).
    @ObservationIgnored private var checkingLink = false
    /// The last `applySidebar` call, which the next one waits for.
    @ObservationIgnored var sidebarTail: Task<Void, Never>?
    /// The run loop returned on its own (blocked or stopped): `start()` may run a new one. Tracked so a loop's own end
    /// is observable; `stop()`'s transition is observed through its `runEnded` write (`task` is not tracked).
    private var runEnded = false
    /// The current link carried a quit notice (`daemon.stopping` with `restart` false); the loop ends with the link.
    /// Per link: `adopt` clears it, so a notice left by a stopped loop never reaches the next connection.
    @ObservationIgnored private var stopAnnounced = false
    /// Bumped by every `start()` and `stop()`: a stop whose wait saw a newer one leaves the state to it.
    @ObservationIgnored private var lifecycle = 0
    /// The loop whose link `link` is: only that loop clears it (an older loop winding down never touches a newer link).
    @ObservationIgnored private var linkOwner: Int?
    /// Loops started so far (each `run` is numbered by it).
    @ObservationIgnored private(set) var loopsStarted = 0
    @ObservationIgnored private var mismatchHookRan = false
    /// This streak's hellos ask the mismatched daemon to restart once idle (#494, ADR 0006). Cleared on the next
    /// connection and by `stop()`.
    @ObservationIgnored private var asksRestartWhenIdle = false
    /// This streak's answers carried a drain: hellos stop asking (only `requestRestartWhenIdle()` asks again).
    @ObservationIgnored private var drainSeen = false
    /// How often a mismatched daemon that drains is asked again (its answer carries the progress).
    static let drainPollInterval: Duration = .seconds(1)
    /// The protocol this app speaks, for the drain policy (tests stand in a newer app).
    @ObservationIgnored var appProtocol = ProtocolVersion.current
    /// The connected daemon's `Welcome.protocolVersion` (ADR 0036); nil while not connected. UI hides what it predates
    /// (`supports(method:)`); `DaemonClient` refuses to send it.
    public private(set) var peerProtocol: Int?
    /// This link's older in-window daemon was asked to restart once idle (`restartOlderDaemonWhenIdle`).
    @ObservationIgnored var olderDaemonRestartAsked = false
    /// This app's `CFBundleShortVersionString`, set on This Mac's store (#1259): a local daemon on an older build is
    /// restarted like an older protocol. Nil (tests, other stores) compares nothing.
    @ObservationIgnored public var appVersion: String?
    /// The link's `Welcome.daemonVersion`; nil while not connected.
    @ObservationIgnored var peerDaemonVersion: String?
    /// The connected daemon runs from an executable that is gone or in the updater's unpacked copy (`Welcome.staleExecutable`, #1259).
    public private(set) var daemonExecutableStale = false
    /// Automatic restarts asked of a daemon on this app's protocol (older build or stale executable) in this app run:
    /// capped by `maxUpdateRestarts`, so a daemon launchd keeps starting from the wrong copy is left to the person.
    @ObservationIgnored var updateRestartsAsked = 0
    /// The older build last asked to restart (#1259): the same build back after a restart (launchd resolved another,
    /// older copy) is left to the person.
    @ObservationIgnored var olderBuildAsked: String?
    /// This link's automatic restart request failed: the restart is offered to the person (`olderDaemonUpdatePending`).
    var olderDaemonAskFailed = false
    /// This link's daemon reported a drain (Welcome or `daemon.drain`): one that ends without a restart was cancelled,
    /// so an older daemon's update is offered again (`olderDaemonUpdatePending`).
    private(set) var olderDaemonDrainSeen = false

    public init(
        connector: any DaemonConnecting,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onVersionMismatch: (@Sendable (MismatchInfo) async -> Bool)? = nil,
        remoteRefreshTimeout: Duration = .seconds(5),
        stableAfter: Duration = .seconds(10),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        joinsTopics: Bool = true,
        cleansNames: Bool = false
    ) {
        self.joinsTopics = joinsTopics
        self.cleansNames = cleansNames
        self.stableAfter = stableAfter
        self.now = now
        self.remoteRefreshTimeout = remoteRefreshTimeout
        self.connector = connector
        self.backoff = backoff
        self.sleep = sleep
        self.onVersionMismatch = onVersionMismatch
    }
    deinit { notificationStream.continuation.finish() }

    /// `browser.tabState` (#319): the tab's full state replaces the mirrored one; a session or tab the mirror doesn't
    /// hold (yet) is ignored (its next `session.upserted` carries the live state too).
    private func applyBrowserTabState(_ state: BrowserTabState) {
        guard var session = sessionStore[state.sessionID], var tabs = session.browserTabs,
              let index = tabs.firstIndex(where: { $0.id == state.tab.id }) else { return }
        tabs[index] = state.tab
        session.browserTabs = tabs
        setSession(session)
    }

    /// `session` as the store keeps and answers it: a workspace leads with Overview, no other session has it (#1635).
    private func mirrored(_ session: Session) -> Session {
        if workspaceIDs.contains(session.id) { return session.showingOverview() }
        return session.isProjectWorkspace ? session.withoutOverview() : session
    }

    func setSession(_ session: Session) {
        let session = mirrored(session)
        applySessions([session.id: session])
        for agent in session.agents where !agentWaiters.isEmpty { agentWaiters.removeValue(forKey: agent.id)?(session) }
        if let listed = listWaiters.removeValue(forKey: session.id) { listed(session) }
    }

    /// Called once when the session a create minted the id of is first listed (its event, or the answer if that came first).
    @ObservationIgnored private var listWaiters: [SessionID: @MainActor (Session) -> Void] = [:]
    /// The same for an agent `createAgent` minted the id of.
    @ObservationIgnored var agentWaiters: [AgentID: @MainActor (Session) -> Void] = [:]

    /// New sessions' first prompts until their conversations show them (`AgentSession.sending`).
    @ObservationIgnored public let startingPrompts = StartingPrompts()

    /// Replaces every session (a Welcome, a project's removal): only the ids that differ reach `applySessions`.
    private func setSessions(_ updated: [SessionID: Session]) {
        var changes: [SessionID: Session?] = [:]
        for (id, session) in updated.mapValues(mirrored) where sessionStore[id] != session { changes[id] = session }
        for id in sessionStore.keys where updated[id] == nil { changes[id] = .some(nil) }
        applySessions(changes, replacingAll: true)
    }

    /// The one write path for sessions (nil removes): costs the changed sessions only (#627). Notifies only the reads
    /// whose value changed: each changed session's key, the whole dictionary, the sidebar when a changed session's
    /// `SidebarModel.footprint` did (a field it doesn't render, or an activity time outside `recentActivity`, leaves
    /// it alone; an archive or restore changes the rows) and `attention` when a count moved. `replacingAll` (a whole
    /// replacement) re-sorts the order once instead of a move per session.
    private func applySessions(_ changes: [SessionID: Session?], replacingAll: Bool = false) {
        var changed: [(old: Session?, new: Session?)] = []
        for (id, new) in changes {
            sessionsDiffed += 1
            let old = sessionStore[id]
            if old != new { changed.append((old, new)) }
        }
        guard !changed.isEmpty else { return }
        startingPrompts.settle(changed)
        let at = Date()
        let byActivity = sidebar.sessionSort == .recentActivity
        func footprint(_ session: Session?) -> SidebarModel.Footprint? {
            session.flatMap { SidebarModel.footprint(of: $0, byActivity: byActivity, now: at) }
        }
        var running = attention.running, waiting = attention.waiting
        func tally(_ session: Session?, _ sign: Int) {
            switch session?.status {
            case .running where session.map({ workspaceIDs.contains($0.id) }) != true: running += sign
            case .waiting: waiting += sign
            default: break
            }
        }
        var sidebarChanged = false, membershipChanged = false
        var live = liveSessionCount
        for change in changed {
            if !sidebarChanged { sidebarChanged = footprint(change.old) != footprint(change.new) }
            if (change.old == nil) != (change.new == nil) { membershipChanged = true }
            tally(change.old, -1)
            tally(change.new, 1)
            if let old = change.old, countsAsLive(old) { live -= 1 }
            if let new = change.new, countsAsLive(new) { live += 1 }
        }
        let pending = projections.updates(changed)
        let ids = changed.compactMap { $0.new?.id ?? $0.old?.id }
        // Every read this write moves, announced before (`willSet`) and after the write.
        func announce(_ willSet: Bool) {
            func mark<Value>(_ key: KeyPath<DaemonStore, Value>, _ moved: Bool = true) {
                guard moved else { return }
                if willSet { _$observationRegistrar.willSet(self, keyPath: key) } else { _$observationRegistrar.didSet(self, keyPath: key) }
            }
            for id in ids { mark(\.[observedSession: id]) }
            mark(\.sessionsByID)
            mark(\.sidebarSessions, sidebarChanged)
            mark(\.sessionIDs, membershipChanged)
            mark(\.agentIDs, !pending.agents.isEmpty)
            mark(\.sessionBadges, !pending.badges.isEmpty)
            mark(\.notificationFacts, !pending.notifications.isEmpty)
            mark(\.archivedSessions, !pending.archived.isEmpty)
            mark(\.archivedSessionProjects, !pending.archivedProjects.isEmpty)
            mark(\.sessionNames, !pending.names.isEmpty)
            mark(\.rootSessions, !pending.roots.isEmpty)
            mark(\.needsYouCount, !pending.needsYou.isEmpty)
        }
        announce(true)
        var resort = replacingAll
        for change in changed {
            if let id = change.new?.id ?? change.old?.id { sessionStore[id] = change.new }
            // A move that finds the order out of step (never expected) re-sorts it from the store instead.
            if !resort { resort = !sessionOrder.move(from: change.old, to: change.new) }
        }
        if resort { sessionOrder = SessionOrder(sorting: sessionStore.values) }
        projections.apply(pending)
        announce(false)
        applyAgentContexts(changed)
        let counts = AttentionCounts(running: running, waiting: waiting)
        if counts != attention { attention = counts }
        if live != liveSessionCount { liveSessionCount = live }
        if changed.contains(where: { $0.old?.plan != $0.new?.plan || ($0.old?.status == .archived) != ($0.new?.status == .archived) }) {
            refreshPendingSpawnPlans()
        }
        if changed.contains(where: { ($0.old?.projectRequests ?? $0.new?.projectRequests) != nil }) { refreshProjectRequests() }
        mirrorChanged()
        restartOlderDaemonWhenIdle()
    }

    /// The live `DaemonClient`, for views that subscribe to terminal or agent streams.
    public var client: DaemonClient? { (link as? DaemonClientLink)?.client }

    // MARK: Connection

    /// Starts the connect loop; a no-op while it runs. After a `.blocked` or `.stopped` end it starts a new loop.
    /// A `start()` while a `stop()` is still winding the old loop down is honoured: the new loop runs and the stop
    /// leaves its state alone.
    public func start() {
        guard task == nil || runEnded else { return }
        runEnded = false
        blockingError = nil
        lifecycle += 1
        loopsStarted += 1
        let loop = loopsStarted
        task = Task { await run(loop: loop) }
    }

    /// A connect loop is running (started, not stopped, not blocked). Observable through `runEnded` (`stop()` writes it).
    public var isRunning: Bool { task != nil && !runEnded }

    public func stop() async {
        let old = task
        task = nil
        runEnded = false
        lifecycle += 1
        let mine = lifecycle
        old?.cancel()
        await old?.value
        // A start() came in while the old loop wound down: the state is the new loop's now.
        guard lifecycle == mine else { return }
        LinkLog.logger.notice("\(self.logName, privacy: .public) stopped")
        connection = .connecting
        isUnverified = false
        mismatchPersists = false
        mismatch = nil
        awaitingReplace = false
        mismatchHookRan = false
        asksRestartWhenIdle = false
        drainSeen = false
        blockingError = nil
        skipNextBackoff = false
        let current = link
        link = nil
        peerProtocol = nil
        peerDaemonVersion = nil
        daemonExecutableStale = false
        linkOwner = nil
        await current?.close()
    }

    /// Checks the current link answers (#842); a silently dead one is closed and the redial skips its backoff (cut short
    /// if the loop already sleeps it: the failed check ends the transport, which ends the events first). One check at
    /// a time; a link replaced or a store stopped while it ran is left alone.
    public func checkLink() async {
        guard isRunning, !checkingLink, let checked = link else { return }
        checkingLink = true
        defer { checkingLink = false }
        let generation = linkGeneration
        let alive = await checked.checkAlive()
        LinkLog.logger.notice("\(self.logName, privacy: .public) link check: \(alive ? "alive" : "dead", privacy: .public)")
        guard !alive else { return }
        guard isRunning, linkGeneration == generation else { return }
        if let nap = backoffNap { nap.cancel() } else { skipNextBackoff = true }
        await checked.close()
    }

    /// Cuts a redial's backoff short (#842). Nothing else changes: a connected, blocked or stopped store is left alone.
    public func reconnectNow() {
        backoffNap?.cancel()
    }

    /// Drops any connection and connects again from the first attempt (after the person fixed what blocked it).
    public func restart() async {
        await stop()
        start()
    }

    /// `attempt` resets only when the link that just ended had stayed up for `stableAfter`, so a daemon that accepts
    /// connections and then drops them (even after an event or two) keeps backing off instead of retrying at the
    /// initial delay forever.
    /// State writes after an await check `Task.isCancelled`: a stopped loop may still be winding down beside a new one.
    private func run(loop: Int) async {
        var attempt = 0
        while !Task.isCancelled {
            if connection != .versionMismatch { connection = attempt == 0 ? .connecting : .reconnecting(attempt: attempt) }
            LinkLog.logger.notice("\(self.logName, privacy: .public) connecting (attempt \(attempt))")
            do {
                let link = try await connector.connect(restartWhenIdle: asksRestartWhenIdle && !drainSeen)
                guard !Task.isCancelled else {
                    await link.close()
                    return
                }
                // Topics go out before the link is exposed: a stream resubscribing off `client` finds its topic already held.
                do {
                    try await resendTopics(on: link)
                } catch {
                    await link.close()
                    throw error
                }
                guard !Task.isCancelled else {
                    await link.close()
                    return
                }
                adopt(link)
                let connectedAt = now()
                linkOwner = loop
                syncPush()
                syncActivity()
                syncNotifications() // after Welcome, before the refresh: subscribing later loses news a slow refresh spans (no replay)
                syncVisibility()
                // A daemon that answers nothing (or never) here must not break the connection or stall its events.
                await refreshRemoteBounded()
                for await sequenced in link.events {
                    apply(cleansNames ? SequencedEvent(seq: sequenced.seq, event: RemoteNames.clean(sequenced.event)) : sequenced)
                }
                let lasted = connectedAt.duration(to: now())
                let why = Task.isCancelled ? " (stopped)" : stopAnnounced ? " (daemon stopping)" : ""
                LinkLog.logger.notice("\(self.logName, privacy: .public) link ended after \(lasted, privacy: .public) at seq \(self.lastSeq)\(why, privacy: .public)")
                if linkOwner == loop {
                    self.link = nil
                    peerProtocol = nil
                    peerDaemonVersion = nil
                    daemonExecutableStale = false
                    linkOwner = nil
                }
                await link.close()
                guard !Task.isCancelled else { return }
                if stopAnnounced {
                    connection = .stopped
                    runEnded = true
                    return
                }
                attempt = lasted >= stableAfter ? 1 : attempt + 1
                connection = .reconnecting(attempt: attempt)
            } catch let error as ProtocolError where error.code == .versionMismatch {
                guard !Task.isCancelled else { return }
                LinkLog.logger.notice("\(self.logName, privacy: .public) version mismatch: \(error.message, privacy: .public)")
                attempt += 1
                connection = .versionMismatch
                switch await handleMismatch(error) {
                case .retryNow: continue
                case .pollDrain:
                    do { try await sleep(Self.drainPollInterval) } catch { return }
                    continue
                case .backOff: break
                case .cancelled: return
                }
            } catch let error as any PermanentConnectError {
                guard !Task.isCancelled else { return }
                LinkLog.logger.notice("\(self.logName, privacy: .public) blocked: \(String(describing: type(of: error)), privacy: .public)")
                // Retrying can't fix it: stop here until the person acts (`start()`/`restart()`).
                block(error)
                return
            } catch {
                guard !Task.isCancelled else { return }
                LinkLog.logger.notice("\(self.logName, privacy: .public) connect failed: \(LinkLog.reason(error), privacy: .public)")
                attempt += 1
                connection = .reconnecting(attempt: attempt)
            }
            if skipNextBackoff {
                skipNextBackoff = false
                LinkLog.logger.notice("\(self.logName, privacy: .public) redialling at once")
                continue
            }
            LinkLog.logger.notice("\(self.logName, privacy: .public) backing off \(self.backoff.delay(forAttempt: attempt), privacy: .public)")
            // Woken by `reconnectNow()` (the nap cancelled, not this loop): redial at once.
            let nap = Task.immediate { [sleep, delay = backoff.delay(forAttempt: attempt)] in try await sleep(delay) }
            backoffNap = nap
            defer { backoffNap = nil }
            do {
                try await withTaskCancellationHandler { try await nap.value } onCancel: { nap.cancel() }
            } catch {
                if Task.isCancelled || !(error is CancellationError) { return }
            }
        }
    }

    private enum MismatchStep { case retryNow, pollDrain, backOff, cancelled }

    /// One mismatch of the run loop: records it, then follows a drain (#494), asks for one, or runs the replace hook.
    private func handleMismatch(_ error: ProtocolError) async -> MismatchStep {
        let info = MismatchInfo(message: error.message, details: error.mismatch)
        mismatch = info
        guard let onVersionMismatch else { return .backOff }
        if let drain = info.drain, !drain.isIdle {
            // The daemon waits for its agents: follow its progress, never replace it meanwhile. Asked once: later hellos
            // only read progress, so a cancel from a same-version client sticks.
            asksRestartWhenIdle = true
            drainSeen = true
            awaitingReplace = false
            return .pollDrain
        }
        if drainSeen {
            // Idle, or the drain ended (done or cancelled): the hook replaces the daemon from this copy (an idle one restarts
            // its own job, which may run another copy's binary). Asked once per streak, as below.
            asksRestartWhenIdle = true
        }
        if !asksRestartWhenIdle, DaemonReplacePolicy.mayRequestDrainAutomatically(info.details, appProtocol: appProtocol) {
            // Nothing is lost waiting: ask at once. A daemon that can't drain answers without `drain` and gets the hook.
            asksRestartWhenIdle = true
            return .retryNow
        }
        // Replacing the daemon kills its terminals and agents: asked once per streak, never on a loop. Without a hook (a
        // remote host) there is nothing to ask and neither flag is set.
        if mismatchHookRan {
            // A declined streak still waits for the person; only a replace that didn't take persists.
            if !awaitingReplace { mismatchPersists = true }
        } else {
            mismatchHookRan = true
            let replaced = await onVersionMismatch(info)
            guard !Task.isCancelled else { return .cancelled }
            awaitingReplace = !replaced
        }
        return .backOff
    }

    /// The connect-time refresh, inline (its answer must land before the events that follow) but bounded: past
    /// `remoteRefreshTimeout` it is cancelled and abandoned like a failure (a late answer never touches state).
    private func refreshRemoteBounded() async {
        let (done, finish) = AsyncStream.makeStream(of: Void.self)
        let timeout = remoteRefreshTimeout
        let refresh = Task { [self] in
            do { try await refreshRemote(takingPendingPairing: true) } catch { Self.logger.debug("remote refresh failed: \(error)") }
            finish.yield()
        }
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            Self.logger.debug("remote refresh timed out")
            finish.yield()
        }
        for await _ in done { break }
        timer.cancel()
        refresh.cancel()
    }

    /// Synchronous on purpose: `runEnded` turns true only as the loop returns, so a `start()` can't run a second loop
    /// beside this one. No link is open here: the loop closed its own before reconnecting.
    private func block(_ error: any PermanentConnectError) {
        blockingError = error
        connection = .blocked(reason: String(describing: error))
        runEnded = true
    }

    private func reportHostName() {
        if let name = hostSettings?.name { hostNameReported?(name) }
    }

    private func adopt(_ link: any DaemonLink) {
        let welcome = cleansNames ? RemoteNames.clean(link.welcome) : link.welcome
        for line in LinkLog.welcome(welcome) { LinkLog.logger.notice("\(self.logName, privacy: .public) \(line, privacy: .public)") }
        self.link = link
        linkGeneration += 1
        peerProtocol = welcome.protocolVersion
        peerDaemonVersion = welcome.daemonVersion
        daemonExecutableStale = welcome.staleExecutable == true
        olderDaemonRestartAsked = false
        olderDaemonAskFailed = false
        skipNextBackoff = false
        notifications.link += 1
        stopAnnounced = false
        hostID = welcome.hostID
        projects = welcome.snapshot.projects
        setSidebar(welcome.snapshot.sidebar ?? .empty)
        accounts = welcome.snapshot.accounts
        defaultAccountIDs = welcome.snapshot.defaultAccountIDs
        // A daemon that predates the map sends only Claude's.
        if defaultAccountIDs[.claude] == nil, let legacy = welcome.snapshot.defaultAccountID { defaultAccountIDs[.claude] = legacy }
        usage = welcome.snapshot.usage
        providers = welcome.snapshot.providers
        fullDiskAccess = welcome.snapshot.fullDiskAccess
        vmImage = welcome.snapshot.vmImage
        adoptClones(welcome)
        mergeQueues = Dictionary(welcome.snapshot.mergeQueues.map { ($0.projectID, $0) }) { _, last in last }
        databaseProblem = welcome.snapshot.databaseProblem
        isUnverified = welcome.unverified == true
        hostSettings = welcome.snapshot.hostSettings
        reportHostName()
        drain = welcome.snapshot.drain
        olderDaemonDrainSeen = drain != nil
        modelCatalogs = welcome.snapshot.modelCatalogs
        adoptSlashCommands(welcome.snapshot)
        lowSpaceVolumes = welcome.snapshot.lowSpaceVolumes
        accountLogins = [:]; diskScanProgress = [:]
        pendingPersonApprovals = []
        pendingPairing = nil
        devices = []
        remoteStatus = nil
        invitation = nil
        invitationResult = nil
        setSessions(Dictionary(welcome.snapshot.sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest }))
        lastSeq = welcome.seq
        epoch = welcome.epoch
        connection = .connected(daemonVersion: welcome.daemonVersion)
        mismatchHookRan = false
        asksRestartWhenIdle = false
        drainSeen = false
        mismatchPersists = false
        mismatch = nil
        awaitingReplace = false
        restartOlderDaemonWhenIdle()
    }

    private func apply(_ sequenced: SequencedEvent) {
        let signpost = Perf.client.beginInterval(Perf.Name.eventApply, id: Perf.client.makeSignpostID(), "\(sequenced.event.name, privacy: .public)")
        defer { Perf.client.endInterval(Perf.Name.eventApply, signpost) }
        // Before the seq guard: the daemon's hello replay of pending approvals carries the Welcome's own seq.
        switch sequenced.event {
        case .personApprovalRequested(let request): notePersonApproval(request)
        case .personApprovalResolved(let id): notePersonApprovalResolved(id)
        default: break
        }
        guard sequenced.seq > lastSeq else { return }
        lastSeq = sequenced.seq
        switch sequenced.event {
        case .projectUpserted(let project):
            LinkLog.logger.notice("\(self.logName, privacy: .public) \(LinkLog.projectChanges(old: self.project(project.id), new: project), privacy: .public)")
            upsert(project)
        case .projectRemoved(let removed):
            LinkLog.logger.notice("\(self.logName, privacy: .public) project \(removed.projectID, privacy: .public) removed")
            dropProject(removed.projectID)
        case .sidebar(let layout): applySidebarEvent(layout)
        case .accountsDefault(let value): defaultAccountIDs[value.provider ?? .claude] = value.accountID
        case .sessionUpserted(let session): setSession(session)
        case .sessionRemoved(let removed): applySessions([removed.sessionID: Session?.none])
        case .agentContext(let update): applyAgentContext(update)
        case .vmImageUpdated(let state): vmImage = state
        case .projectClones(let clones): projectClones = clones.clones
        case .mergeQueueUpdated(let queue): noteMergeQueue(queue)
        case .usageUpdated(let usage): self.usage = usage
        case .modelCatalogUpdated(let provider, let models): modelCatalogs[provider] = models
        case .slashCommandsUpdated(let provider, let names, let details):
            slashCommandsByProvider[provider] = names
            slashCommandDetailsByProvider[provider] = details.isEmpty ? nil : details
        case .slashCommandUsageUpdated(let provider, let usage): slashCommandUsageByProvider[provider] = usage.isEmpty ? nil : usage
        case .providersUpdated(let providers): self.providers = providers
        case .accountsUpdated(let accounts):
            self.accounts = accounts
            // A finished sign-in of an account the daemon removed (a new account whose sign-in failed) has nothing to show.
            let known = Set(accounts.map(\.id))
            accountLogins = accountLogins.filter { id, state in
                if case .finished = state { known.contains(id) } else { true }
            }
        case .accountLoginNeedsCode(let target):
            // Asked again after a submitted code: that code didn't work.
            let asked = accountLogins[target.accountID]
            accountLogins[target.accountID] = asked == .checkingCode || asked == .codeRejected ? .codeRejected : .needsCode
        case .accountLoginResult(let result):
            accountLogins[result.accountID] = .finished(error: result.ok ? nil : result.error ?? String(localized: "The sign-in failed."))
        case .pairingRequested(let info): pendingPairing = info
        case .pairingResult(let result): if result.id == pendingPairing?.id { pendingPairing = nil }
        case .devicesUpdated(let list): devices = list
        case .remoteStatusUpdated(let status): remoteStatus = status
        case .invitationResult(let result):
            // Only the open invitation's end counts: a late result for an older one must not clear a newer one.
            guard result.id == invitation?.id else { break }
            invitation = nil
            invitationResult = result
        case .hostAccessUpdated(let access): fullDiskAccess = access.fullDiskAccess
        case .hostSettingsUpdated(let settings):
            hostSettings = settings
            reportHostName()
        case .daemonDrain(let event):
            drain = event.drain
            if event.drain != nil { olderDaemonDrainSeen = true }
        case .browserTabState(let state): applyBrowserTabState(state)
        case .browserViewer(let event): deliverBrowserViewer(event)
        case .browserAgentPointer(let event): browserPointerStreams.deliver(event.pointer, to: event.tabID)
        case .browserSectionAction(let action): browserSectionStreams.deliver(action, to: action.tabID)
        case .layoutRevealed(let reveal): layoutRevealFanOut.yield(reveal)
        case .browserApprovalRequested, .browserApprovalResolved: break  // site approval is gone; an older daemon may still send these
        case .personApprovalRequested, .personApprovalResolved: break  // applied above, before the seq guard
        case .heldMessageHeld, .heldMessageResolved: break  // an older daemon's (ADR 0062): this app has no card for them
        case .diskLowSpace(let report): lowSpaceReportFanOut.yield(report)  // one-shot; the menu bar helper notifies from it
        case .simulatorHighCPU(let report): highCPUReportFanOut.yield(report)  // one-shot; the menu bar helper notifies from it
        case .diskLowSpaceState(let state): lowSpaceVolumes = state.volumes
        case .diskUsageProgress(let progress): diskScanProgress[progress.projectID] = progress
        case .panelView(let view): panelViewFanOut.yield(view)  // not mirrored: panel models follow `panelViews()`
        case .simulatorNotes(let notes): simulatorNotesStreams.deliver(notes, to: notes.tabID)
        case .browserNotes(let notes): browserNotesStreams.deliver(notes, to: notes.tabID)  // not mirrored: `TabNotesModel` follows its tab's
        case .daemonStopping(let notice):
            // A quit: the daemon won't come back by itself, so the loop ends once the link does. A restart takes the
            // ordinary reconnect path.
            guard !notice.restart else { break }
            stopAnnounced = true
            connection = .stopped
        }
    }

    /// Mirrors the layout and orders `projects` by it: unknown ids are skipped; projects the layout omits keep their
    /// relative order after the listed ones.
    private func applySidebarEvent(_ layout: SidebarLayout) {
        setSidebar(layout)
        let byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var placed = Set<ProjectID>()
        var result: [Project] = []
        for id in layout.projectIDs {
            if let project = byID[id], placed.insert(id).inserted { result.append(project) }
        }
        result += projects.filter { !placed.contains($0.id) }
        if result.map(\.id) != projects.map(\.id) { projects = result }
    }

    /// The one write path for `sidebar`: a change also wakes `sidebarSessions` readers (the model's order, groups and
    /// row equality depend on the layout).
    private func setSidebar(_ layout: SidebarLayout) {
        guard layout != sidebar else { return }
        _$observationRegistrar.willSet(self, keyPath: \.sidebarSessions)
        sidebar = layout
        _$observationRegistrar.didSet(self, keyPath: \.sidebarSessions)
    }

    /// Drops the project, its sessions (through `setSessions`, so each session's readers wake) and, through the
    /// handlers, its trust. Idempotent for the project and its handlers: an unknown or already dropped project runs
    /// no handler. Its sessions are dropped even then: `removeProject`'s own answer can arrive before `session.upserted`
    /// events the daemon sequenced ahead of `project.removed`, re-adding sessions of the dropped project; the later
    /// `project.removed` then finds the project gone and clears those orphans.
    private func dropProject(_ id: ProjectID) {
        let knew = projects.contains { $0.id == id }
        if knew { projects.removeAll { $0.id == id }; diskScanProgress[id] = nil; mergeQueues[id] = nil }
        setSidebar(Self.pruned(sidebar, removing: id))
        // Only the project's sessions: removals, without diffing the rest of the store.
        applySessions(Dictionary(uniqueKeysWithValues: sessionStore.values.filter { $0.projectID == id }.map { ($0.id, Session?.none) }))
        guard knew else { return }
        for handler in projectRemovedHandlers { handler(id) }
    }

    // MARK: Intents

    /// Internal so the store's extensions in other files send requests too.
    func send(_ request: Request) async throws -> Response {
        guard let link else { throw ClientError.connectionClosed }
        let response = try await link.request(request)
        if case .failure(let error) = response { throw cleansNames ? RemoteNames.clean(error) : error }
        return switch cleansNames ? RemoteNames.clean(response) : response {
        case .session(let session): .session(mirrored(session))
        case .sessionCreated(let created):
            .sessionCreated(SessionCreated(session: mirrored(created.session), promptError: created.promptError, agentID: created.agentID))
        case let other: other
        }
    }

    /// `send` for a request the person waits on (#989): the link is checked beside it (`checkLink`), so a silently dead
    /// one is closed and the request fails (`connectionClosed`, or the transport's own error) within the check's deadline
    /// instead of hanging until the transport watchdog ends it. The check isn't cancelled with the request (one runs at a
    /// time: it may guard another request too). Background requests use plain `send` (no ping each).
    func sendChecked(_ request: Request) async throws -> Response {
        guard link != nil else { throw ClientError.connectionClosed }
        Task { await checkLink() }
        return try await send(request)
    }

    @discardableResult
    public func addProject(path: String, space: SpaceID? = nil) async throws -> Project {
        guard case .project(let project) = try await send(.projectAdd(ProjectAddParams(path: path, space: space))) else { throw ClientError.unexpectedResponse }
        if !projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }

    /// What `createSession` with the same parameters would make (branch, directory, name), without making it.
    public func previewWorkspace(projectID: ProjectID, name: String, prompt: String? = nil, workspace: WorkspaceRequest?) async throws -> WorkspacePreview {
        let params = SessionPreviewParams(projectID: projectID, name: name, workspace: workspace, prompt: prompt)
        guard case .workspacePreview(let preview) = try await send(.sessionPreviewWorkspace(params)) else { throw ClientError.unexpectedResponse }
        return preview
    }

    /// Creates a session. With a `prompt` the daemon sends it to the new session's core agent; if that first turn can't
    /// start, `promptError` says why and the session is kept. The answer's session is inserted only if its event hasn't
    /// arrived, so a newer event is never overwritten. `provider` nil is the project's default (else Claude); one the host
    /// can't run is refused (`providerUnavailable`, thrown). `settings` = the core agent's own model/effort/mode (#866).
    /// `agentID` + `attachments` (#908): the pending core agent id files were uploaded under, and the first prompt's attachments.
    /// `workItem`: the issue the session is started on (245).
    /// `sessionID` (128): the client-minted id; `onListed` runs once when that session first appears, before the answer.
    @discardableResult
    public func createSession(
        projectID: ProjectID, name: String, prompt: String? = nil, workspace: WorkspaceRequest?, accountID: AccountID? = nil, autoName: Bool? = nil,
        provider: ProviderID? = nil, settings: AgentSettings? = nil, agentID: AgentID? = nil, attachments: [PromptAttachment]? = nil,
        sessionID: SessionID? = nil, workItem: WorkItem? = nil, onListed: (@MainActor (Session) -> Void)? = nil
    ) async throws -> CreatedSession {
        let params = SessionCreateParams(
            projectID: projectID, name: name, workspace: workspace, accountID: accountID, prompt: prompt, autoName: autoName, provider: provider,
            settings: settings, agentID: agentID, attachments: attachments, sessionID: sessionID, workItem: workItem)
        // The first prompt shows (faded) in the core agent's transcript from the listing on, until the conversation has it.
        let first = StartingPrompts.message(text: prompt, attachments: attachments)
        var startingAgent: AgentID?
        if let sessionID, first != nil || onListed != nil {
            listWaiters[sessionID] = { [weak self] session in
                if let first, let agent = session.defaultAgent?.id {
                    startingAgent = agent
                    self?.startingPrompts.set(first, for: agent)
                }
                onListed?(session)
            }
        }
        defer { if let sessionID { listWaiters[sessionID] = nil } }
        let created: SessionCreated
        do {
            guard case .sessionCreated(let answer) = try await send(.sessionCreate(params)) else { throw ClientError.unexpectedResponse }
            created = answer
        } catch {
            if let startingAgent { startingPrompts.remove(startingAgent) }
            throw error
        }
        if sessionStore[created.session.id] == nil { setSession(created.session) }
        if created.promptError != nil, let startingAgent { startingPrompts.remove(startingAgent) }
        return CreatedSession(session: created.session, promptError: created.promptError)
    }

    /// Forks a session from a finished turn's reply (`session.fork`, #147). The answer's session is inserted only if its
    /// event hasn't arrived (same rule as `createSession`). Refusals (`forkPointNotFound`, `branchExists`, ...) throw and
    /// leave the mirror untouched.
    @discardableResult
    public func forkSession(_ params: SessionForkParams) async throws -> CreatedSession {
        guard case .sessionCreated(let created) = try await send(.sessionFork(params)) else { throw ClientError.unexpectedResponse }
        if sessionStore[created.session.id] == nil { setSession(created.session) }
        return CreatedSession(session: created.session, promptError: created.promptError)
    }

    /// Renames a session and/or (worktree sessions) its branch; nil leaves a field alone. The answer is upserted into a
    /// session the mirror knows, like `setSessionAccount`'s; the daemon's `sessionUpserted` event carries the same value.
    /// A refusal (`invalidRequest`, `invalidBranchName`, `branchExists`, ...) throws and leaves the mirror untouched.
    @discardableResult
    public func renameSession(_ id: SessionID, name: String?, branch: String?) async throws -> Session {
        guard case .session(let session) = try await send(.sessionRename(SessionRenameParams(sessionID: id, name: name, branch: branch))) else { throw ClientError.unexpectedResponse }
        if sessionStore[session.id] != nil { setSession(session) }
        return session
    }

    /// Archives a session (`session.archive`). Never asks for the worktree's removal (#749): a pool slot is released, a
    /// legacy folder kept. `force` discards uncommitted changes (and stops a working agent). `ifIdle` (#836) is refused
    /// `workRunning` while work runs: archive without asking, ask on that refusal; `stopWork` then stops it.
    @discardableResult
    /// Its children are kept (detached, `children: keep`, the behaviour before #1268) until the apps ask through `ArchiveFlow`.
    public func archiveSession(_ id: SessionID, force: Bool, ifIdle: Bool = false, stopWork: Bool = false) async throws -> Session {
        try await archiveSession(SessionArchiveParams(
            sessionID: id, removeWorktree: false, force: force, ifIdle: ifIdle, stopWork: stopWork, children: .keep
        ))
    }

    /// Sends `params` as built by an `ArchiveFlow` (#1268): its refusals are the flow's questions (`ArchiveFlow.question`).
    @discardableResult
    public func archiveSession(_ params: SessionArchiveParams) async throws -> Session {
        guard case .session(let session) = try await send(.sessionArchive(params)) else { throw ClientError.unexpectedResponse }
        return session
    }

    /// Restores an archived session (`session.unarchive`); the change arrives as an event. A session whose worktree can't
    /// come back (a pool slot's branch that can't be checked out again, a removed folder) fails with `worktreeMissing` and
    /// stays archived.
    @discardableResult
    public func unarchiveSession(_ id: SessionID) async throws -> Session {
        guard case .session(let session) = try await send(.sessionUnarchive(SessionTarget(sessionID: id))) else { throw ClientError.unexpectedResponse }
        return session
    }

    /// Answers `agent`'s pending approval or question `requestID` with `decision`. Sent only while connected and while that
    /// agent still holds that request (request ids are an agent's own: another agent may wait on the same one). A stale
    /// click, or none pending, sends nothing: `.stale`; a request already gone (`notFound`, answered
    /// elsewhere) is `.stale` too. Not connected (no snapshot yet, or reconnecting) → `.notLoaded`, nothing sent.
    @discardableResult
    public func respondToPending(session: SessionID, agent: AgentID, requestID: String, decision: PermissionDecision) async throws -> PendingResponse {
        guard case .connected = connection else { return .notLoaded }
        guard currentRequestID(session: session, agent: agent) == requestID else { return .stale }
        do {
            guard case .accepted = try await send(.agentRespond(AgentRespondParams(agentID: agent, requestID: requestID, decision: decision))) else {
                throw ClientError.unexpectedResponse
            }
        } catch let error as ProtocolError where error.code == .notFound {
            return .stale
        }
        return .sent
    }

    /// The id of the request `agent` waits on (any kind; nil agent: the session's `firstPendingRequest`); nil when none.
    public func currentRequestID(session: SessionID, agent: AgentID?) -> String? {
        sessionStore[session]?.pendingRequest(of: agent)?.request.requestID
    }

    /// Waits until the store is connected (has a Welcome snapshot), up to `timeout`; true once connected. Checks every
    /// 50 ms: used once per notification action, never in a loop.
    public func waitUntilConnected(timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if case .connected = connection { return true }
            guard clock.now < deadline, !Task.isCancelled else { return false }
            try? await clock.sleep(for: min(.milliseconds(50), clock.now.duration(to: deadline)))
        }
    }

    /// Tells the daemon a client is showing the session's `agent` (nil: all of them), which clears its unread mark. The change arrives as an event.
    @discardableResult
    public func markSeen(_ id: SessionID, agent: AgentID? = nil) async throws -> Session {
        guard case .session(let session) = try await send(.sessionMarkSeen(SessionSeenParams(sessionID: id, agentID: agent))) else { throw ClientError.unexpectedResponse }
        return session
    }

    /// Asks the daemon to re-probe (`host.checkAccess`); the answer replaces `fullDiskAccess`. A failure (disconnected,
    /// refused, older daemon) leaves it as it was and is only logged.
    public func checkFullDiskAccess() async {
        do {
            guard case .hostAccess(let access) = try await send(.hostCheckAccess) else { throw ClientError.unexpectedResponse }
            fullDiskAccess = access.fullDiskAccess
        } catch {
            Self.logger.debug("Full Disk Access check failed: \(error)")
        }
    }

    // MARK: VM images

    /// `vmImage.*` (#1045). The answers are dropped: every change arrives as `vmImage.updated`, and an answer may come
    /// after a newer one.
    public func refreshVMImage() async throws { try await sendVMImage(.vmImageStatus) }
    /// `xcode` = a version or build (nil: the active Xcode); `source` = the image to pull instead of the registry's tag;
    /// `update` also deletes the images of Xcodes no longer installed (#1067).
    public func setUpVMImage(xcode: String? = nil, source: String? = nil, update: Bool = false) async throws {
        try await sendVMImage(.vmImageSetup(VMImageSetupParams(xcode: xcode, source: source, update: update)))
    }
    public func cancelVMImageSetup() async throws { try await sendVMImage(.vmImageCancel) }
    public func deleteVMImage(build: String) async throws {
        try await sendVMImage(.vmImageDelete(VMImageDeleteParams(build: build)))
    }

    private func sendVMImage(_ request: Request) async throws {
        guard case .vmImage = try await send(request) else { throw ClientError.unexpectedResponse }
    }

    // MARK: Remote

    /// Loads `device.list` and `remote.status` (the Devices pane's refresh). Leaves `pendingPairing` alone: after
    /// connect only pairing events change it, so a status answered before a pairing ended can't bring it back.
    /// Throws when either request fails; the fields stay as they were.
    public func refreshRemote() async throws {
        try await refreshRemote(takingPendingPairing: false)
    }

    /// `takingPendingPairing` (the connect-time refresh only): the status's pending pairing replaces `pendingPairing`,
    /// picking up a request made before this connection (or clearing one from the last).
    private func refreshRemote(takingPendingPairing: Bool) async throws {
        let revision = invitationRevision
        let listRevision = devicesRevision
        guard case .devices(let list) = try await send(.deviceList) else { throw ClientError.unexpectedResponse }
        let statusRevision = remoteStatusRevision
        guard case .remoteStatus(let status) = try await send(.remoteStatus) else { throw ClientError.unexpectedResponse }
        guard !Task.isCancelled else { return }
        // A `devices` event pushed while this was in flight is newer than the answer.
        if listRevision == devicesRevision { devices = list }
        // A status pushed (or configured) while this was in flight is newer than the answer.
        if statusRevision == remoteStatusRevision { remoteStatus = status }
        // An invitation created, cancelled or ended while this was in flight is newer than the status read.
        if revision == invitationRevision { invitation = status.invitation }
        if takingPendingPairing { pendingPairing = status.pendingPairing }
    }

    /// Approves the pending request `id`; the daemon then publishes `devices`. `pendingPairing` clears only on success.
    public func approvePairing(_ id: String) async throws {
        _ = try await send(.pairingApprove(id: id))
        clearPending(id)
    }

    public func denyPairing(_ id: String) async throws {
        _ = try await send(.pairingDeny(id: id))
        clearPending(id)
    }

    /// Revokes a paired device; the list changes with the daemon's `devices` event.
    public func revokeDevice(_ id: String) async throws {
        _ = try await send(.deviceRevoke(id: id))
    }

    /// Applies a partial remote configuration (`remote.configure`); the answer is the new status. Throws on a refusal,
    /// leaving `remoteStatus` as it was.
    public func configureRemote(_ params: RemoteConfigureParams) async throws {
        guard case .remoteStatus(let status) = try await send(.remoteConfigure(params)) else { throw ClientError.unexpectedResponse }
        remoteStatus = status
        // A configure that moves the listener cancels the open invitation, so the answer is the truth.
        invitation = status.invitation
    }

    /// Asks this daemon to quit, or to restart (`daemon.shutdown`; local connections only, a remote host refuses it).
    /// The daemon answers before it stops; a quit then arrives as `daemon.stopping`, which ends this store's loop
    /// (`.stopped`).
    /// `whenIdle` (#494): the daemon first waits for its agents (`drain`), and `cancelDrain()` gives that up. `holdNewWork`
    /// (#1248; nil = the daemon's default, hold): whether prompts queue until the restart.
    public func shutdownDaemon(restart: Bool, whenIdle: Bool = false, holdNewWork: Bool? = nil) async throws {
        let params = DaemonShutdownParams(restart: restart, whenIdle: whenIdle ? true : nil, holdNewWork: whenIdle ? holdNewWork : nil)
        guard case .accepted = try await send(.daemonShutdown(params)) else {
            throw ClientError.unexpectedResponse
        }
    }

    /// Gives up the daemon's restart/quit waiting for idle agents (`daemon.cancelDrain`, #494); held prompts go on.
    public func cancelDrain() async throws {
        guard case .accepted = try await send(.daemonCancelDrain) else { throw ClientError.unexpectedResponse }
    }

    /// Under a version mismatch the person chose "restart when idle" (#494): this store's hellos ask the daemon for it
    /// from now on, the next one at once.
    public func requestRestartWhenIdle() async {
        await stop()
        asksRestartWhenIdle = true
        start()
    }

    /// Opens an invitation (`invitation.create`), replacing any open one, and clears the last result. Throws the
    /// daemon's refusal (`remoteUnavailable` while nothing listens), leaving the state as it was.
    public func createInvitation() async throws -> Invitation {
        guard case .invitation(let created) = try await send(.invitationCreate) else { throw ClientError.unexpectedResponse }
        invitation = created
        invitationResult = nil
        return created
    }

    /// Cancels invitation `id`. The open invitation clears only when its id matches, also when the daemon answers
    /// `notFound` (it is gone already), which is rethrown.
    public func cancelInvitation(_ id: String) async throws {
        do {
            _ = try await send(.invitationCancel(id: id))
        } catch let error as ProtocolError where error.code == .notFound {
            if invitation?.id == id { invitation = nil }
            throw error
        }
        if invitation?.id == id { invitation = nil }
    }

    /// Forgets how the last invitation ended (the pair sheet calls it once the person has seen the outcome).
    public func dismissInvitationResult() {
        invitationResult = nil
    }

    /// The addresses this Mac could listen on (`remote.interfaces`), for the bind picker.
    public func loadInterfaces() async throws -> [RemoteInterface] {
        guard case .remoteInterfaces(let list) = try await send(.remoteInterfaces) else { throw ClientError.unexpectedResponse }
        return list
    }

    private func clearPending(_ id: String) {
        if pendingPairing?.id == id { pendingPairing = nil }
    }

    /// Applies the ops as one atomic unit on the daemon (all or nothing). A workspace's are planned on the mirrored
    /// layout, so they are sent without Overview; nothing left to ask sends nothing.
    @discardableResult
    public func applyLayout(_ ops: [LayoutOp], to session: SessionID) async throws -> Session {
        var ops = ops
        if workspaceIDs.contains(session) {
            ops = LayoutOp.withoutOverview(ops)
            if ops.isEmpty, let current = self.session(session) { return current }
        }
        guard case .session(let updated) = try await send(.layoutApply(LayoutApplyParams(sessionID: session, ops: ops))) else { throw ClientError.unexpectedResponse }
        return updated
    }

    @discardableResult
    public func applyLayout(_ op: LayoutOp, to session: SessionID) async throws -> Session {
        try await applyLayout([op], to: session)
    }

    @discardableResult
    public func openTerminal(session: SessionID, preset: String? = nil, cols: UInt16 = 80, rows: UInt16 = 24) async throws -> TerminalInfo {
        let params = TerminalOpenParams(sessionID: session, preset: preset, cols: cols, rows: rows)
        guard case .terminal(let info) = try await send(.terminalOpen(params)) else { throw ClientError.unexpectedResponse }
        return info
    }

    @discardableResult
    public func restartTerminal(_ id: TerminalID, cols: UInt16 = 80, rows: UInt16 = 24) async throws -> TerminalInfo {
        guard case .terminal(let info) = try await send(.terminalRestart(TerminalRestartParams(terminalID: id, cols: cols, rows: rows))) else { throw ClientError.unexpectedResponse }
        return info
    }

    public func closeTerminal(_ id: TerminalID) async throws {
        guard case .accepted = try await send(.terminalClose(TerminalTarget(terminalID: id))) else { throw ClientError.unexpectedResponse }
    }

    /// `session`: judged on that session's workspace (#1271); an older daemon answers for the project root.
    public func projectTrust(_ id: ProjectID, session: SessionID? = nil) async throws -> ProjectTrustStatus {
        let target = ProjectTrustTarget(projectID: id, sessionID: session)
        guard case .projectTrust(let status) = try await send(.projectTrust(target)) else { throw ClientError.unexpectedResponse }
        return status
    }

    @discardableResult
    public func setProjectTrust(_ id: ProjectID, hash: String?, session: SessionID? = nil) async throws -> Project {
        let params = SetTrustParams(projectID: id, hash: hash, sessionID: session)
        guard case .project(let project) = try await send(.projectSetTrust(params)) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }

    /// Changes one layered project setting (`project.updateSetting`): `user`/`shared` nil leaves that layer alone. The
    /// answer is upserted.
    @discardableResult
    public func updateProjectSetting(
        _ id: ProjectID, key: ProjectSettingKey, user: SettingChange?, shared: SettingChange?
    ) async throws -> Project {
        let params = UpdateProjectSettingParams(projectID: id, key: key, user: user, shared: shared)
        guard case .project(let project) = try await send(.projectUpdateSetting(params)) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }

    /// Changes one setting of `panel` in the project's User file (`project.setPanelSetting`, ADR 0058); `.unset` removes it
    /// there. The answer is upserted.
    @discardableResult
    public func setPanelSetting(_ id: ProjectID, panel: String, field: PanelSettingField, user: HostSettingValue? = nil, shared: HostSettingValue? = nil) async throws -> Project {
        let params = SetPanelSettingParams(projectID: id, panel: panel, field: field, user: user, shared: shared)
        guard case .project(let project) = try await send(.projectSetPanelSetting(params)) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }

    /// Renames the project; the answer is upserted.
    @discardableResult
    public func renameProject(_ id: ProjectID, name: String) async throws -> Project {
        guard case .project(let project) = try await send(.projectRename(ProjectRenameParams(projectID: id, name: name))) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }

    /// Gives up the name the person gave: the daemon reads the project's files again and follows them (`project.resetName`).
    @discardableResult
    public func resetProjectName(_ id: ProjectID) async throws -> Project {
        guard case .project(let project) = try await send(.projectResetName(ProjectTarget(projectID: id))) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }

    /// Removes the project (`project.remove`): its work stops (`force`; else live work is refused `sessionBusy`), its
    /// state goes, `removeWorktrees` deletes the clean owned worktrees. The answer is applied at once (the
    /// `project.removed` event then changes nothing); a refusal throws and leaves the mirror alone.
    @discardableResult
    public func removeProject(_ id: ProjectID, removeWorktrees: Bool, force: Bool) async throws -> ProjectRemoval {
        let params = ProjectRemoveParams(projectID: id, removeWorktrees: removeWorktrees, force: force)
        guard case .projectRemoved(let removal) = try await send(.projectRemove(params)) else { throw ClientError.unexpectedResponse }
        dropProject(removal.projectID)
        return removal
    }

    // MARK: Accounts (the list itself changes only through the `accounts` event)

    @discardableResult
    public func createAccount(label: String, provider: ProviderID? = nil) async throws -> Account {
        guard case .account(let account) = try await send(.accountCreate(AccountCreateParams(label: label, provider: provider))) else { throw ClientError.unexpectedResponse }
        return account
    }

    public func renameAccount(_ id: AccountID, label: String) async throws {
        guard case .account = try await send(.accountRename(AccountRenameParams(accountID: id, label: label))) else { throw ClientError.unexpectedResponse }
    }

    public func removeAccount(_ id: AccountID, force: Bool) async throws {
        guard case .accepted = try await send(.accountRemove(AccountRemoveParams(accountID: id, force: force))) else { throw ClientError.unexpectedResponse }
    }

    public func refreshAccount(_ id: AccountID) async throws {
        guard case .account = try await send(.accountRefresh(AccountTarget(accountID: id))) else { throw ClientError.unexpectedResponse }
    }

    /// Starts `id`'s browser sign-in and returns the link to open (http or https only; anything else is refused and that
    /// sign-in cancelled). `isNew`: the account was created for this sign-in, so the daemon removes it if the sign-in
    /// fails, is cancelled or this app's connection ends first. Its events may overtake this answer, so the answer only
    /// sets `.waiting` when no event has set the state yet.
    public func startAccountLogin(_ id: AccountID, isNew: Bool) async throws -> URL {
        accountLogins[id] = nil
        guard case .accountLoginURL(let link) = try await send(.accountLogin(AccountLoginParams(accountID: id, isNewAccount: isNew))) else {
            throw ClientError.unexpectedResponse
        }
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else {
            _ = try? await send(.accountLoginCancel(AccountTarget(accountID: id)))
            accountLogins[id] = nil
            throw ClientError.unexpectedResponse
        }
        if accountLogins[id] == nil { accountLogins[id] = .waiting }
        return url
    }

    /// The code the sign-in page showed, for a sign-in that takes one (`.needsCode`, `.codeRejected`): the state is
    /// `.checkingCode` until the result, or `.codeRejected` when the CLI asks again. Set before the request goes out, so
    /// an `account.loginNeedsCode` overtaking the answer still reads as a rejection; a refused submit restores it.
    public func submitAccountLoginCode(_ id: AccountID, code: String) async throws {
        let before = accountLogins[id]
        if before?.takesCode == true { accountLogins[id] = .checkingCode }
        do {
            guard case .accepted = try await send(.accountLoginSubmitCode(AccountLoginCodeParams(accountID: id, code: code))) else {
                throw ClientError.unexpectedResponse
            }
        } catch {
            if accountLogins[id] == .checkingCode { accountLogins[id] = before }
            throw error
        }
    }

    /// Stops `id`'s sign-in (no result follows) and forgets its state.
    public func cancelAccountLogin(_ id: AccountID) async throws {
        guard case .accepted = try await send(.accountLoginCancel(AccountTarget(accountID: id))) else { throw ClientError.unexpectedResponse }
        accountLogins[id] = nil
    }

    /// Pins `agent` to an account (nil: back to the default). Refused with `accountLocked` once it has a conversation, unless
    /// `restart`: the daemon then clears that conversation and re-pins (callers confirm first).
    public func setAgentAccount(_ agent: AgentID, in sessionID: SessionID, accountID: AccountID?, restart: Bool = false) async throws {
        let params = SetAccountParams(sessionID: sessionID, accountID: accountID, restart: restart ? true : nil, agentID: agent)
        guard case .session(let session) = try await send(.sessionSetAccount(params)) else { throw ClientError.unexpectedResponse }
        if sessionStore[session.id] != nil { setSession(session) }
    }

    public func setProjectDefaultAccount(_ projectID: ProjectID, accountID: AccountID?) async throws {
        guard case .project(let project) = try await send(.projectSetDefaultAccount(SetProjectAccountParams(projectID: projectID, accountID: accountID))) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
    }

    /// Sets the provider (nil: Claude) and account (nil: inherit the provider's global default; a System id or an account)
    /// new sessions in the project start with, in one call. The answer is the updated project, upserted like
    /// `setProjectDefaultAccount`'s; agents that already exist keep their provider.
    public func setProjectDefault(_ projectID: ProjectID, provider: ProviderID?, accountID: AccountID?) async throws {
        let params = SetProjectDefaultParams(projectID: projectID, provider: provider, accountID: accountID)
        guard case .project(let project) = try await send(.projectSetDefault(params)) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
    }

    /// Sets a provider's (nil: Claude's) global default account (nil id: Default). The mirror follows the daemon's `accounts.default` event.
    public func setDefaultAccount(_ id: AccountID?, provider: ProviderID? = nil) async throws {
        guard case .defaultAccount = try await send(.accountSetDefault(SetDefaultAccountParams(accountID: id, provider: provider))) else { throw ClientError.unexpectedResponse }
    }

    // MARK: Agent settings (model, effort, permission mode)

    /// Sets the agent's own overrides (all-nil clears them). The answer is the updated agent, upserted into its session
    /// like `setSessionAccount`'s; the daemon's `sessionUpserted` event carries the same value.
    public func setAgentSettings(_ agentID: AgentID, _ settings: AgentSettings) async throws {
        guard case .agent(let agent) = try await sendChecked(.agentSetSettings(SetAgentSettingsParams(agentID: agentID, settings: settings))) else { throw ClientError.unexpectedResponse }
        replace(agent)
    }

    /// `/clear`: the agent starts a fresh Claude session in the same tab. The answer is the cleared agent, upserted into its
    /// session like `setAgentSettings`'s; the daemon's `sessionUpserted` event carries the same value. A refusal throws.
    @discardableResult
    public func clearAgent(_ agentID: AgentID) async throws -> Agent {
        guard case .agent(let agent) = try await sendChecked(.agentClear(AgentTarget(agentID: agentID))) else { throw ClientError.unexpectedResponse }
        replace(agent)
        return agent
    }

    /// A prompt the app sends itself (the palette's Compact, #1318), without an `AgentSession`. A running turn takes it
    /// queued behind the turn. A refusal throws.
    public func promptAgent(_ agentID: AgentID, text: String) async throws {
        guard case .accepted = try await sendChecked(.agentPrompt(AgentPromptParams(agentID: agentID, text: text)))
        else { throw ClientError.unexpectedResponse }
    }

    /// Puts `agent` in its session (nothing happens for one the mirror doesn't know). A daemon before 225 keeps the account,
    /// the unread mark and the outcome on the session, so its agent answers without them: the mirror's stay (#1454).
    func replace(_ agent: Agent) {
        for var session in sessionStore.values {
            guard let index = session.agents.firstIndex(where: { $0.id == agent.id }) else { continue }
            var agent = agent
            if let peerProtocol, peerProtocol < ProtocolVersion.agentOwnState {
                let mirrored = session.agents[index]
                (agent.accountID, agent.unread, agent.outcome) = (mirrored.accountID, mirrored.unread, mirrored.outcome)
            }
            session.agents[index] = agent
            setSession(session)
            break
        }
    }
}

// Event helpers outside the class body (SwiftLint `type_body_length`); same file, so they reach its private state.
extension DaemonStore {
    private func countsAsLive(_ session: Session) -> Bool { session.status != .archived && !workspaceIDs.contains(session.id) }

    /// The counts `applySessions` keeps by difference, afresh: which sessions are workspaces changed.
    private func recountSessions() {
        let counts = AttentionCounts(sessions: sessionStore.values, workspaces: workspaceIDs)
        if counts != attention { attention = counts }
        let live = sessionStore.values.count(where: countsAsLive)
        if live != liveSessionCount { liveSessionCount = live }
    }

    func upsert(_ project: Project) {
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        } else {
            // The daemon places it with a following `sidebar` event.
            projects.append(project)
        }
    }

    /// `agentContexts` after a sessions write (#630): each changed session's agents take its value; agents it lost, nil.
    private func applyAgentContexts(_ changed: [(old: Session?, new: Session?)]) {
        for change in changed {
            for agent in change.old?.agents ?? [] where change.new?.agents.contains(where: { $0.id == agent.id }) != true {
                agentContexts.set(agent.id, nil)
            }
            for agent in change.new?.agents ?? [] { agentContexts.set(agent.id, agent.context) }
        }
    }

    /// `agent.context` (#630): moves only that agent's cell; an agent no mirrored session has is ignored.
    private func applyAgentContext(_ update: AgentContext) {
        guard sessionStore[update.sessionID]?.agents.contains(where: { $0.id == update.agentID }) == true else { return }
        agentContexts.set(update.agentID, update.context)
    }
}
