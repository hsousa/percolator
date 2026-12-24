import Darwin
import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// The menu bar helper's logic (#110), in `Shared` so the Mac unit tests cover it: This Mac's store, Restart/Quit
/// asked first then sent as `daemon.shutdown`, and when the helper quits on its own: the daemon quit (`.stopped`), the
/// helper was orphaned (parent is launchd: checked on each disconnect and every `orphanCheckInterval`), the daemon
/// never answered within `startupTimeout` (a mismatch is an answer). A version mismatch never quits it (#1165): it is shown in the status line
/// (and logged at error level) while the store keeps retrying, since its own daemon may still be taking the socket.
@MainActor @Observable
final class MenuBarHelperModel {
    struct Effects {
        var confirm: @MainActor (DaemonActionPrompt) -> DaemonActionPrompt.Choice
        var showFailure: @MainActor (String) -> Void
        /// Ends the helper (exit 0; the daemon's supervisor relaunches any exit while it runs, #1165).
        var terminate: @MainActor () -> Void
        var parentPID: @MainActor () -> pid_t
        var sleep: @Sendable (Duration) async throws -> Void
        /// Posts the notification for a `disk.lowSpace` (#806) or `simulator.highCPU` report (#1573); a later one for the
        /// same volume or simulator replaces it.
        var notify: @MainActor (HelperNotice) -> Void = { _ in }
        /// Removes delivered notifications by identifier (their volume is no longer low, their simulator calm or gone).
        var retract: @MainActor ([String]) -> Void = { _ in }
        /// The high-CPU episodes announced (their start by udid), kept across helper processes so a relaunched one neither
        /// announces an episode again nor leaves its notice up.
        var loadEpisodes: @MainActor () -> [String: Date] = { [:] }
        var saveEpisodes: @MainActor ([String: Date]) -> Void = { _ in }
        /// Records a version mismatch at error level (persisted): one line per mismatch streak.
        var logMismatch: @MainActor (String) -> Void = { _ in }
        /// Asks before shutting down an in-use or outside simulator; true = go on.
        var confirmShutDown: @MainActor (SlotSimulatorShutdownPrompt) -> Bool = { _ in false }
        /// A refused simulator request.
        var showSimulatorFailure: @MainActor (String) -> Void = { _ in }
    }

    static let startupTimeout: Duration = .seconds(10)
    static let orphanCheckInterval: Duration = .seconds(5)

    let store: DaemonStore
    /// This Mac's build/test queue (#192), followed from `start()`.
    let slots: SlotQueue
    @ObservationIgnored private let effects: Effects
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var hasConnected = false
    private(set) var isQuitting = false
    /// Test seams (internal): the startup check's task, and every connection state the watcher has handled so far.
    @ObservationIgnored private(set) var startupCheck: Task<Void, Never>?
    @ObservationIgnored private(set) var handledConnections: [DaemonStore.Connection] = []
    /// The low-space list the retract watcher last handled (test seam too).
    @ObservationIgnored private(set) var lowSpaceHandled: [DiskLowVolume] = []
    /// The busy simulators the queue last showed, and those announced while it showed nothing (test seam too).
    @ObservationIgnored private(set) var highCPUHandled: Set<String>
    /// `Effects.loadEpisodes`.
    @ObservationIgnored private var highCPUAnnounced: [String: Date]
    /// The mismatch text while the daemon on the socket speaks another protocol; nil once the store leaves the mismatch.
    private(set) var mismatchText: String?

    /// `slots` defaults to the queue over `store`'s connection (tests pass one over a fake source).
    init(store: DaemonStore, effects: Effects, slots: SlotQueue? = nil) {
        self.store = store
        self.effects = effects
        self.slots = slots ?? SlotQueue(source: { store.client })
        highCPUAnnounced = effects.loadEpisodes()
        highCPUHandled = Set(highCPUAnnounced.keys)
    }

    isolated deinit {
        for watcher in watchers { watcher.cancel() }
    }

    var summary: SidebarModel { SidebarModel(projects: store.projects, sessions: store.sidebarSessions, layout: store.sidebar) }
    var attention: AttentionCounts { store.attention }
    var isConnected: Bool { if case .connected = store.connection { true } else { false } }

    /// The popover's status line: version and protocol while connected, reconnecting, or the mismatch.
    var statusLine: MenuBarStatusLine {
        let welcome = store.link.map { ($0.welcome.daemonVersion, $0.welcome.protocolVersion) }
        return MenuBarStatusLine.make(
            connection: store.connection, welcome: welcome, mismatch: store.mismatch, mismatchText: mismatchText)
    }

    /// `Low disk space · 12 GB free` while a watched volume is below `disk.lowSpace` (#806); nil otherwise or while
    /// not connected (the list would be stale).
    var lowSpaceLine: String? { isConnected ? LowSpacePresentation.menuLine(for: store.lowSpaceVolumes) : nil }
    var lowSpaceLabel: String { LowSpacePresentation.accessibilityLabel(for: store.lowSpaceVolumes) }

    /// `2 running · 3 waiting`, then `· N sims` while any simulator is booted; nil while nothing is queued or booted (or
    /// the queue isn't live).
    var queueLine: String? { Self.queueLine(for: slots.shown) }

    static func queueLine(for snapshot: SlotSnapshot) -> String? {
        guard snapshot.simulators?.isEmpty == false else { return SlotQueueSummary(snapshot: snapshot).line }
        return BuildQueueSummary.text(for: snapshot)
    }

    /// Asks first for an in-use or outside one (the daemon never does). `usedBy`: its session's name.
    func shutDown(_ simulator: BootedSimulator, usedBy: String?) async {
        if let prompt = SlotSimulatorShutdownPrompt(simulator, usedBy: usedBy), !effects.confirmShutDown(prompt) { return }
        do {
            try await slots.shutDownSimulator(simulator.udid)
        } catch {
            effects.showSimulatorFailure(ErrorMessage.text(for: error))
        }
    }

    func keep(_ simulator: BootedSimulator) async {
        do {
            try await slots.keepSimulator(simulator.udid, minutes: SimulatorKeep.defaultMinutes)
        } catch {
            effects.showSimulatorFailure(ErrorMessage.text(for: error))
        }
    }

    /// Opens (or reuses) the session's tab on the device, then `open`s the session showing it.
    func showInSession(_ simulator: BootedSimulator, open: @MainActor (SessionID, String) -> Void) async {
        guard let session = simulator.sessionID else { return }
        do {
            _ = try await store.openSimulatorTab(session: session, udid: simulator.udid, region: nil)
            open(session, simulator.udid)
        } catch {
            effects.showSimulatorFailure(ErrorMessage.text(for: error))
        }
    }

    /// Runs the job's session's waiting jobs next; a refusal is shown (`showFailure`).
    func runNext(_ job: SlotJob) async {
        guard let session = job.sessionID else { return }
        do {
            try await slots.prioritize(session)
        } catch {
            effects.showFailure(ErrorMessage.text(for: error))
        }
    }

    /// Connects and starts the watchers; once per launch (a second call does nothing).
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        // Before the store connects: a report is one-shot, never replayed.
        let reports = store.lowSpaceReports()
        let highCPU = store.simulatorHighCPUReports()
        store.start()
        slots.start()
        let store = self.store
        let slots = self.slots
        let sleep = effects.sleep
        let startupCheck = Task { [weak self] in
            do { try await sleep(Self.startupTimeout) } catch { return }
            // `isConnected` too: the connection watcher may not have seen `.connected` yet. A mismatch is an answer too:
            // the store keeps retrying until its own daemon takes the socket (#1165).
            guard let self, !hasConnected, !isConnected, mismatchText == nil, store.connection != .versionMismatch else { return }
            quit()
        }
        self.startupCheck = startupCheck
        watchers = [
            Task { [weak self] in
                for await connection in Observations({ store.connection }) {
                    guard let self else { return }
                    connectionChanged(connection)
                    handledConnections.append(connection)
                }
            },
            startupCheck,
            Task { [notify = effects.notify] in
                for await report in reports { notify(LowSpacePresentation.notice(for: report)) }
            },
            Task { [weak self, retract = effects.retract] in
                for await volumes in Observations({ store.lowSpaceVolumes }) {
                    guard let self else { return }
                    let gone = LowSpacePresentation.retracted(from: lowSpaceHandled, to: volumes)
                    if !gone.isEmpty { retract(gone) }
                    lowSpaceHandled = volumes
                }
            },
            Task { [weak self] in
                for await report in highCPU { self?.announce(report) }
            },
            Task { [weak self] in
                // nil while the queue isn't live or the daemon hasn't looked yet: that says nothing about its simulators.
                for await simulators in Observations({ slots.isLive ? slots.shown.simulators : nil }) {
                    guard let self else { return }
                    if let simulators { simulatorsChanged(simulators) }
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    do { try await sleep(Self.orphanCheckInterval) } catch { return }
                    guard let self else { return }
                    if isOrphaned { quit() }
                }
            },
        ]
    }

    func restartDaemon() async { await perform(.restart) }
    func quitDaemon() async { await perform(.quit) }

    /// One notification per episode, whether its report or the queue tells of it first.
    private func announce(_ report: SimulatorHighCPU) {
        let simulator = report.simulator
        let since = simulator.highCPUSince ?? .distantPast
        guard highCPUAnnounced[simulator.udid] != since else { return }
        highCPUAnnounced[simulator.udid] = since
        effects.saveEpisodes(highCPUAnnounced)
        // A live queue may still be a step behind the report: then only one it showed busy can be over.
        if !slots.isLive { highCPUHandled.insert(simulator.udid) }
        effects.notify(SimulatorHighCPUPresentation.notice(for: report, session: simulator.sessionID.flatMap { store.session($0)?.name }))
    }

    /// Takes back the notices of simulators calm or gone, and announces an episode whose one-shot report was missed (the
    /// helper wasn't connected).
    private func simulatorsChanged(_ simulators: [BootedSimulator]) {
        let busy = SimulatorHighCPUPresentation.busy(simulators)
        let over = highCPUHandled.subtracting(busy)
        if !over.isEmpty {
            effects.retract(SimulatorHighCPUPresentation.retracted(from: highCPUHandled, to: busy))
            for udid in over { highCPUAnnounced[udid] = nil }
            effects.saveEpisodes(highCPUAnnounced)
        }
        highCPUHandled = busy
        for simulator in simulators where simulator.highCPUSince != nil {
            announce(SimulatorHighCPU(simulator: simulator, cores: ProcessInfo.processInfo.activeProcessorCount))
        }
    }

    private var isOrphaned: Bool { effects.parentPID() == 1 }

    private func perform(_ action: DaemonActionPrompt.Action) async {
        let prompt = DaemonActionPrompt(action: action, sessions: store.sessions, connection: store.connection, mismatch: store.mismatch)
        let choice = effects.confirm(prompt)
        guard choice != .cancel else { return }
        do {
            try await store.shutdownDaemon(restart: action == .restart, whenIdle: choice == .whenIdle)
        } catch {
            // The daemon publishes its quit notice before it writes the answer: handled first, the notice quits the
            // helper, whose stop closes the link under the request. The quit happened; nothing to report.
            if isQuitting || store.connection == .stopped { return }
            effects.showFailure(ErrorMessage.text(for: error))
        }
    }

    private func connectionChanged(_ connection: DaemonStore.Connection) {
        switch connection {
        case .connected:
            hasConnected = true
            mismatchText = nil
            // A daemon that is back is followed at once, not after the queue's back-off.
            slots.retryNow()
        case .stopped:
            quit()
        case .reconnecting, .blocked:
            // Any streak of mismatches is over (the status line, the startup check and the next log follow the store).
            mismatchText = nil
            if isOrphaned { quit() }
        case .versionMismatch:
            // An older daemon still on the socket during a replace, or (persisting) a build bug: the helper ships with
            // its daemon. Show it and let the store keep retrying; never quit, or the icon is gone until a restart.
            guard mismatchText == nil else { return }
            let text = Self.mismatchText(for: store.mismatch)
            mismatchText = text
            effects.logMismatch(text)
        case .connecting:
            mismatchText = nil
        }
    }

    /// The daemon's own text, or ours when the store has none (it was cleared by a reconnect or stop meanwhile).
    static func mismatchText(for info: MismatchInfo?) -> String {
        info?.message ?? String(localized: "The daemon runs a different version of Percolator.")
    }

    /// Stops the store, then terminates. `quit()` may run inside a watcher it cancels: cancelling only
    /// ends that watcher's loop, and the stop and terminate run in a task of their own.
    private func quit() {
        guard !isQuitting else { return }
        isQuitting = true
        for watcher in watchers { watcher.cancel() }
        let store = self.store
        let slots = self.slots
        let terminate = effects.terminate
        Task {
            await store.stop()
            // After the store: no link left, so stopping never waits on an unfollow.
            await slots.stop()
            terminate()
        }
    }
}
