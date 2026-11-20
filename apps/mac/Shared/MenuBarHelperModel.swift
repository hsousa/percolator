import Darwin
import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// The menu bar helper's logic (#110), in `Shared` so the Mac unit tests cover it: This Mac's store, Restart/Quit
/// asked first then sent as `daemon.shutdown`, and when the helper quits on its own: the daemon quit (`.stopped`), the
/// helper was orphaned (parent is launchd: checked on each disconnect and every `orphanCheckInterval`), the daemon
/// never answered within `startupTimeout`, or it speaks another protocol (shown for `mismatchNoticeDuration`, then
/// the helper exits with `versionMismatchExitCode`, so the daemon doesn't relaunch it).
@MainActor @Observable
final class MenuBarHelperModel {
    struct Effects {
        var confirm: @MainActor (DaemonActionPrompt) -> DaemonActionPrompt.Choice
        var showFailure: @MainActor (String) -> Void
        /// Ends the helper with this exit status (0, or `versionMismatchExitCode`).
        var terminate: @MainActor (Int32) -> Void
        var parentPID: @MainActor () -> pid_t
        var sleep: @Sendable (Duration) async throws -> Void
        /// Posts the notification for a `disk.lowSpace` report (#806); a later one for the volume replaces it.
        var notify: @MainActor (LowSpacePresentation.Notice) -> Void = { _ in }
        /// Removes delivered low-space notifications by identifier (their volume is no longer low).
        var retract: @MainActor ([String]) -> Void = { _ in }
    }

    static let startupTimeout: Duration = .seconds(10)
    static let orphanCheckInterval: Duration = .seconds(5)
    static let mismatchNoticeDuration: Duration = .seconds(3)
    /// The exit status after a version mismatch: `EX_PROTOCOL` (76, sysexits). PercolatorCore's `MenuBarSupervisor`
    /// has the same constant under the same name (Core can't import the app): on it the supervisor stops relaunching
    /// the helper until the daemon restarts, since a relaunch would meet the same daemon. Any other status is relaunched.
    static let versionMismatchExitCode = Int32(EX_PROTOCOL)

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
    /// The mismatch text, shown in place of the rows until the helper quits.
    private(set) var mismatchText: String?

    /// `slots` defaults to the queue over `store`'s connection (tests pass one over a fake source).
    init(store: DaemonStore, effects: Effects, slots: SlotQueue? = nil) {
        self.store = store
        self.effects = effects
        self.slots = slots ?? SlotQueue(source: { store.client })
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

    /// `2 running · 3 waiting`; nil while nothing is queued (or the queue isn't live).
    var queueLine: String? { Self.queueLine(for: slots.snapshot) }

    static func queueLine(for snapshot: SlotSnapshot) -> String? { SlotQueueSummary(snapshot: snapshot).line }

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
        store.start()
        slots.start()
        let store = self.store
        let sleep = effects.sleep
        let startupCheck = Task { [weak self] in
            do { try await sleep(Self.startupTimeout) } catch { return }
            // `isConnected` too: the connection watcher may not have seen `.connected` yet.
            guard let self, !hasConnected, !isConnected else { return }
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
            // A daemon that is back is followed at once, not after the queue's back-off.
            slots.retryNow()
        case .stopped:
            quit()
        case .reconnecting, .blocked:
            if isOrphaned { quit() }
        case .versionMismatch:
            // Not expected (the helper ships with its daemon): say so briefly, then go.
            guard mismatchText == nil else { return }
            mismatchText = Self.mismatchText(for: store.mismatch)
            let sleep = effects.sleep
            watchers.append(Task { [weak self] in
                do { try await sleep(Self.mismatchNoticeDuration) } catch { return }
                self?.quit(exitCode: Self.versionMismatchExitCode)
            })
        case .connecting:
            break
        }
    }

    /// The daemon's own text, or ours when the store has none (it was cleared by a reconnect or stop meanwhile).
    static func mismatchText(for info: MismatchInfo?) -> String {
        info?.message ?? String(localized: "The daemon runs a different version of Percolator.")
    }

    /// Stops the store, then terminates with `exitCode`. `quit()` may run inside a watcher it cancels: cancelling only
    /// ends that watcher's loop, and the stop and terminate run in a task of their own.
    private func quit(exitCode: Int32 = 0) {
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
            terminate(exitCode)
        }
    }
}
