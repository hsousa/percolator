import Foundation
import os
import PercolatorProtocol

/// Supplies terminal streams for `terminal.subscribe` and takes input; implemented by `TerminalSupervisor`.
protocol TerminalAttaching: Sendable {
    /// Subscribes at once; a snapshot attach's bytes come later (`TerminalAttachment.resolved()`), so a caller that must
    /// not stall (the connection loop) awaits them elsewhere.
    func startAttach(_ id: TerminalID, answersQueries: Bool) async throws -> TerminalAttachment
    /// `typist` is who sent it (typing provenance, #491).
    func write(_ bytes: Data, to id: TerminalID, by typist: Typist) async -> Bool
}

/// What a client gets when it attaches: the terminal's state, size, replay of the scrollback (or the mirror's VT
/// snapshot) and a subscriber for every later byte. `detach` stops the subscription and is safe to call more than once.
struct TerminalAttachment: Sendable {
    let info: TerminalInfo
    let cols: UInt16
    let rows: UInt16
    /// The stream's offsets: the replay covers [replayStart, replayEnd), live bytes follow from replayEnd.
    let replayStart: UInt64
    let replay: Data
    let replayEnd: UInt64
    /// The hub offset of the first live byte (= `replayEnd` for a byte replay). A snapshot's stream offsets are its own:
    /// it covers [0, n) and live bytes are renumbered to follow it (a snapshot can be longer than everything ever written).
    let liveStart: UInt64
    let snapshot: Bool
    let subscriber: TerminalSubscriber
    let detach: @Sendable () -> Void
    /// The snapshot still being formatted (`replay` is empty until `resolved()`).
    var pendingSnapshot: TerminalSnapshotTicket?

    /// A live chunk's hub offset as a stream offset.
    func streamOffset(_ hubOffset: UInt64) -> UInt64 { hubOffset - liveStart + replayEnd }

    /// With its snapshot in `replay` (live bytes queue in the subscriber meanwhile, bounded by its limit: an overflow
    /// ends it like any slow client); nil if the task was cancelled first.
    func resolved() async -> TerminalAttachment? {
        guard let pendingSnapshot else { return self }
        guard let bytes = await pendingSnapshot.value() else { return nil }
        return TerminalAttachment(
            info: info, cols: cols, rows: rows, replayStart: 0, replay: Data(bytes), replayEnd: UInt64(bytes.count),
            liveStart: liveStart, snapshot: true, subscriber: subscriber, detach: detach
        )
    }
}

extension TerminalAttaching {
    /// `startAttach` with its snapshot (if any) in hand.
    func attach(_ id: TerminalID, answersQueries: Bool) async throws -> TerminalAttachment {
        let pending = try await startAttach(id, answersQueries: answersQueries)
        guard let attachment = await pending.resolved() else {
            pending.detach()
            throw CancellationError()
        }
        return attachment
    }
}

/// Owns every terminal's `PTYProcess`: opens them in a session's workspace, keeps the session's `terminals` in step
/// with what the processes do, and stops them on close, archive and shutdown.
/// Output goes to `hub`; session state goes through `StateStore`, which alone publishes state events.
actor TerminalSupervisor: TerminalAttaching {
    typealias EnvironmentProvider = @Sendable () async -> [String: String]

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "terminals")

    private struct Entry {
        let process: PTYProcess?
        /// The session the terminal belongs to.
        let sessionID: SessionID
        var info: TerminalInfo
        var size: PTYSize
        var closing = false
        var watcher: Task<Void, Never>?
        let scrollback: ScrollbackStore?
        /// Its libghostty-vt mirror (ADR 0049): fed everything the hub gets, kept across restarts; nil if it couldn't be made.
        let mirror: TerminalMirror?
        /// Looks up the foreground program on output and input (#1392); per launch, cancelled when the process exits.
        let probe: ForegroundProgramProbe?
    }

    nonisolated let hub = TerminalOutputHub()
    /// OSC 9/777 notifications from the terminals' output (#194), rate-limited per terminal.
    nonisolated let alerts: TerminalAlertRouter
    /// Who other than the person last typed into each terminal (ADR 0005, #491); forgotten on teardown.
    nonisolated let typists: TerminalTypists
    private let store: StateStore
    private let configs: ProjectConfigs
    private let environment: EnvironmentProvider
    private let shell: URL
    private let registry: ProcessGroupRegistry
    private let paths: PercolatorPaths?
    private let scrollbackCapacity: Int
    private let flushInterval: Duration
    private let flushMaxStaleness: Duration
    /// Times the periodic flush: its tick and how long a terminal has been dirty (tests drive it with a manual clock).
    private let flushClock: any Clock<Duration>
    /// Time on `flushClock` since this supervisor was made.
    private let flushElapsed: @Sendable () -> Duration
    private let subscriberPendingLimit: Int
    private let now: @Sendable () -> Date
    /// Times the foreground-program checks (#1392); separate from `flushClock` so flush tests count only their sleepers.
    private let programClock: any Clock<Duration>
    /// The names for a foreground process group (`ForegroundProgram.read`; tests substitute it).
    private let programReader: @Sendable (pid_t) -> [String]?
    private var entries: [TerminalID: Entry] = [:]
    /// `waitForExit` callers, resumed by the exit, a close or shutdown.
    private var exitWaiters: [TerminalID: [CheckedContinuation<Int32?, Never>]] = [:]
    /// Panel runs being started or rerun (`runForPanel`), by tab and name: a second click meanwhile is busy, never a
    /// second terminal.
    private var startingPanelRuns: Set<String> = []
    private var shuttingDown = false
    /// Resolves the session's or project's Xcode at each launch (#1066); nil = none (tests).
    private var xcodeChoices: XcodeChoices?
    // `close` and `teardown` work during shutdown on purpose: an explicit close or archive must still remove terminals. A clean
    // stop leaves them on disk because `shutdown()` terminates processes without going through `teardown`.
    /// Terminals `restoreAll` has yet to start. A close that gets there first removes the id, so the restore skips it.
    private var pendingRestore: Set<TerminalID> = []
    private var flushed: [TerminalID: UInt64] = [:]
    private var flushTask: Task<Void, Never>?
    /// Idle-flush bookkeeping: the end offset seen at the previous tick, and when a terminal first became dirty.
    private var observed: [TerminalID: UInt64] = [:]
    private var dirtySince: [TerminalID: Duration] = [:]
    /// Each session's last `terminal.theme` (memory only, #1385); its mirrors report `TerminalMirrorTheme.default` without one.
    private var themes: [SessionID: TerminalMirrorTheme] = [:]
    /// Mirror compression bookkeeping: each terminal's end offset at the previous tick.
    private var mirrorSeen: [TerminalID: UInt64] = [:]
    /// The periodic tick's off-actor file writes; synchronous flushes (exit, shutdown) wait for it so an older snapshot can't land after a newer one.
    private var inFlightWrites: Task<[TerminalID: UInt64], Never>?
    #if DEBUG
    /// Test seam: runs after a terminal is persisted and before the shutdown re-check, where `open` can be overtaken.
    var afterPersist: (@Sendable () async -> Void)?
    /// Test seams: after `restoreAll` queued its terminals and before it starts the first; after a teardown marked its entry closing.
    var afterRestoreQueued: (@Sendable () async -> Void)?
    var afterClosing: (@Sendable () async -> Void)?
    #endif
    init(
        store: StateStore,
        configs: ProjectConfigs,
        environment: @escaping EnvironmentProvider,
        shell: URL = URL(filePath: ShellEnvironment.loginShell()),
        registry: ProcessGroupRegistry = .shared,
        paths: PercolatorPaths? = nil,
        flushInterval: Duration = TerminalSupervisor.flushInterval,
        flushMaxStaleness: Duration = TerminalSupervisor.flushMaxStaleness,
        flushClock: any Clock<Duration> = ContinuousClock(),
        scrollbackCapacity: Int = TerminalOutputHub.defaultScrollbackCapacity,
        subscriberPendingLimit: Int = TerminalOutputHub.defaultPendingLimit,
        now: @escaping @Sendable () -> Date = { Date() },
        programClock: any Clock<Duration> = ContinuousClock(),
        programReader: @escaping @Sendable (pid_t) -> [String]? = { ForegroundProgram.read(group: $0) },
        alertLimiter: TerminalAlertRateLimiter = TerminalAlertRateLimiter(),
        typists: TerminalTypists = TerminalTypists()
    ) {
        self.alerts = TerminalAlertRouter(limiter: alertLimiter)
        self.typists = typists
        self.store = store
        self.configs = configs
        self.environment = environment
        self.shell = shell
        self.registry = registry
        self.paths = paths
        self.flushInterval = flushInterval
        self.flushMaxStaleness = flushMaxStaleness
        self.flushClock = flushClock
        flushElapsed = flushClock.stopwatch()
        self.scrollbackCapacity = scrollbackCapacity
        self.subscriberPendingLimit = subscriberPendingLimit
        self.now = now
        self.programClock = programClock
        self.programReader = programReader
    }

    /// At most one foreground-program check per terminal per this, while it shows activity (#1392).
    static let programCheckInterval: Duration = .milliseconds(500)

    // MARK: Open

    /// Starts a terminal in `session`'s workspace. `SessionManager.openTerminal` calls this under the session's operation guard.
    func open(_ params: TerminalOpenParams, session: Session, project: Project) async throws -> TerminalInfo {
        try ensureRunning()
        guard params.cols > 0, params.rows > 0 else {
            throw ProtocolError(code: .invalidRequest, message: "Terminal size must be at least 1x1")
        }
        guard session.terminals.count < TerminalLaunch.maxTerminalsPerSession else { throw Self.tooMany(session) }

        let config = await configs.config(for: project)
        let preset: TerminalConfig?
        if let name = params.preset {
            guard let match = config.terminals.first(where: { $0.name == name }) else {
                throw ProtocolError(code: .invalidRequest, message: "No terminal preset named \(name)")
            }
            preset = match
        } else {
            preset = nil
        }
        return try await start(
            name: preset?.name ?? shell.lastPathComponent, command: preset?.command, preset: preset?.name,
            size: PTYSize(cols: params.cols, rows: params.rows), session: session, project: project, config: config
        )
    }

    /// The Setup terminal (#1374, ADR 0047): `command` (trusted config) in `session`'s workspace with `extraEnvironment`
    /// on top; `notices` printed first. No command: a plain shell under the notices. Wait for it with `waitForExit`.
    func openSetup(
        command: String?, notices: [String], extraEnvironment: [String: String], session: Session, project: Project
    ) async throws -> TerminalInfo {
        try ensureRunning()
        guard session.terminals.count < TerminalLaunch.maxTerminalsPerSession else { throw Self.tooMany(session) }
        let config = await configs.config(for: project)
        // Notices quote repo config (copy/link entries, applied without approval) and error text: control characters are
        // dropped so none reaches the emulator as a sequence.
        let preamble = notices.map { "\u{1B}[33m\(Self.printable($0))\u{1B}[0m\r\n" }.joined()
        return try await start(
            name: Self.setupTerminalName, command: command, preset: nil, size: PTYSize(cols: 120, rows: 32), session: session, project: project,
            config: config, extraEnvironment: extraEnvironment, preamble: preamble.isEmpty ? nil : Data(preamble.utf8)
        )
    }

    static let setupTerminalName = "Setup"

    /// `text` with every control character (C0, DEL, C1) replaced by U+FFFD.
    static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control ? "\u{FFFD}" : $0 }))
    }

    /// What a hidden command (worktree teardown, the merge queue's) in `session`'s workspace runs: the login shell (`-l -c`)
    /// with a terminal's environment and `extraEnvironment` on top. `launch` `.agent`: nobody watches, so Mac UI tests
    /// don't take the screen unless the project says so.
    func hiddenLaunch(
        command: String, extraEnvironment: [String: String], session: Session, project: Project,
        launch: CheckoutEnvironment.Launch = .terminal
    ) async -> (executable: URL, arguments: [String], environment: [String: String], directory: URL) {
        let config = await configs.config(for: project)
        var environment = await launchEnvironment(await environment(), session: session, project: project, config: config, launch: launch)
        environment.merge(extraEnvironment) { _, new in new }
        return (shell, ["-l", "-c", command], environment, session.workspace(in: project))
    }

    /// The exit code once `id` exits on its own; nil when it is closed, killed by a signal, gone, or the daemon stops.
    func waitForExit(_ id: TerminalID) async -> Int32? {
        guard let entry = entries[id], !entry.closing else { return nil }
        if entry.info.state == .exited { return entry.info.exitCode }
        return await withCheckedContinuation { exitWaiters[id, default: []].append($0) }
    }

    private func resumeExitWaiters(_ id: TerminalID, _ code: Int32?) {
        for waiter in exitWaiters.removeValue(forKey: id) ?? [] { waiter.resume(returning: code) }
    }

    /// Sets the Xcode choices every launch resolves (#1066); `Daemon` sets it once, before serving.
    func setXcodeChoices(_ choices: XcodeChoices) { xcodeChoices = choices }

    /// A shell's environment in `session`: `base` with its checkout and chosen Xcode (#1066), then the config's `env` (an
    /// explicit `DEVELOPER_DIR` there wins).
    private func launchEnvironment(
        _ base: [String: String], session: Session, project: Project, config: ResolvedConfig, launch: CheckoutEnvironment.Launch = .terminal
    ) async -> [String: String] {
        var environment = CheckoutEnvironment.addingUIScreen(
            to: CheckoutEnvironment.adding(to: base, session: session, project: project, config: config), project: project, launch: launch)
        if let xcodeChoices { environment = await xcodeChoices.adding(to: environment, session: session, project: project, notify: nil) }
        return TerminalLaunch.environment(base: environment, config: config)
    }

    /// Persists and starts a terminal in `session`'s workspace.
    private func start(
        name: String, command: String?, preset: String?, size: PTYSize,
        session: Session, project: Project, config: ResolvedConfig, extraEnvironment: [String: String] = [:], preamble: Data? = nil,
        directory: URL? = nil, panelRun: PanelRunLink? = nil
    ) async throws -> TerminalInfo {
        let workspace = directory ?? session.workspace(in: project)
        try Self.requireDirectory(workspace)
        let base = await environment()
        var shellEnvironment = await launchEnvironment(base, session: session, project: project, config: config)
        shellEnvironment.merge(extraEnvironment) { _, new in new }
        let configuration = ptyConfiguration(command: command, environment: shellEnvironment, workspace: workspace, size: size)
        let info = TerminalInfo(
            id: TerminalID(host: session.id.host),
            name: name,
            command: command,
            cwd: workspace.path,
            state: .running,
            createdAt: now(),
            preset: preset,
            panelRun: panelRun
        )
        let id = info.id

        // On disk before the shell starts, so a crash right after the spawn still knows about it. The limit and the
        // session's state are checked again inside the store: `session` is the caller's copy.
        let stored = try await typed {
            try await store.updateSession(session.id, durable: true) { session in
                guard session.status != .archived, session.terminals.count < TerminalLaunch.maxTerminalsPerSession else { return }
                session.terminals.append(info)
            }
        }
        guard stored.terminals.contains(where: { $0.id == id }) else {
            if stored.status == .archived { throw ProtocolError(code: .invalidRequest, message: "\(stored.name) is archived") }
            throw Self.tooMany(stored)
        }

        #if DEBUG
        await afterPersist?()
        #endif
        // Shutdown may have run during the awaits above; it only stops processes that exist by now, so nothing may be
        // spawned after this check. Nothing suspends from here to the entry being registered.
        if shuttingDown {
            await unpersist(id, from: session.id)
            throw Self.shuttingDownError
        }
        let mirror = makeMirror(size, session: session.id)
        hub.open(id, capacity: scrollbackCapacity, mirror: mirror)
        // Never scanned for notifications: it is the daemon's text, not the process's.
        if let preamble { appendOwn(preamble, to: id) }
        do {
            try launch(info, in: session.id, projectID: session.projectID, configuration, mirror: mirror)
        } catch {
            hub.remove(id)
            await unpersist(id, from: session.id)
            throw ProtocolError(code: .launchFailed, message: "Couldn't start \(configuration.executable.lastPathComponent): \(error)")
        }
        startFlushing()
        return info
    }

    /// The login shell, with a preset's command line (which comes from trusted config).
    private func ptyConfiguration(command: String?, environment: [String: String], workspace: URL, size: PTYSize) -> PTYConfiguration {
        PTYConfiguration(
            executable: shell, arguments: TerminalLaunch.arguments(command: command), environment: environment,
            currentDirectory: workspace, size: size
        )
    }

    /// Starts the shell and registers the terminal (entry, watcher, output into the hub). Never suspends; the hub channel
    /// must already be open.
    private func launch(
        _ info: TerminalInfo, in sessionID: SessionID, projectID: ProjectID, _ configuration: PTYConfiguration, mirror: TerminalMirror?
    ) throws {
        let id = info.id
        // A scanner per launch (#194): only the process's own bytes are scanned, never seeded scrollback or the
        // restored/restarted markers (those go straight to the hub), and a restart starts from a clean state.
        let scanner = OSCNotificationScanner()
        let probe = ForegroundProgramProbe(interval: Self.programCheckInterval, clock: programClock) { [weak self] in
            await self?.refreshProgram(id)
        }
        let process: PTYProcess
        do {
            process = try PTYProcess.launch(configuration, registry: registry) { [hub, alerts] data in
                // The hub feeds the mirror, which answers unless an older client that answers itself got the bytes (#1386).
                hub.append(data, to: id, own: true, blocking: true)
                alerts.route(scanner.feed(data), session: sessionID, terminal: id)
                probe.poke()
            }
        } catch {
            probe.cancel()
            throw error
        }
        // Weak: the process's output closure holds the mirror.
        mirror?.setReplyTarget { [weak process] reply in _ = process?.send(reply) }
        entries[id] = Entry(
            process: process, sessionID: sessionID, info: info, size: configuration.size, scrollback: scrollbackStore(projectID), mirror: mirror,
            probe: probe
        )
        entries[id]?.watcher = Task { await self.watch(id, process, scanner: scanner, probe: probe) }
    }

    /// Clients only ever see typed errors: a store failure (a session that vanished, a failed write) becomes one.
    @discardableResult private func typed<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch { throw Self.protocolError(error) }
    }

    private static func protocolError(_ error: any Error) -> ProtocolError {
        if let error = error as? ProtocolError { return error }
        if case StateError.unknownSession = error { return ProtocolError(code: .notFound, message: "No such session") }
        return ProtocolError(code: .internalError, message: "Couldn't save terminal state: \(error.localizedDescription)")
    }

    private static func tooMany(_ session: Session) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "\(session.name) already has \(TerminalLaunch.maxTerminalsPerSession) terminals")
    }

    private static var shuttingDownError: ProtocolError {
        ProtocolError(code: .internalError, message: "percolatord is shutting down")
    }

    private func ensureRunning() throws {
        if shuttingDown { throw Self.shuttingDownError }
    }

    /// Takes a terminal that never started (or is closing) out of its session.
    private func unpersist(_ id: TerminalID, from sessionID: SessionID) async {
        do {
            try await store.updateSession(sessionID) { $0.terminals.removeAll { $0.id == id } }
        } catch {
            Self.logger.error("Couldn't remove terminal \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Where OSC 9/777 notifications go (#194): called on a pty reader thread with sanitized text, so it must not block.
    nonisolated func setTerminalAlertHandler(_ handler: TerminalAlertRouter.Handler?) {
        alerts.setHandler(handler)
    }

    // MARK: Restart

    /// Starts a new shell for an exited terminal, keeping its id and scrollback. The preset is looked up again by name, so
    /// an edited preset applies and a deleted one is an error. `SessionManager` calls this under the session's open guard.
    func restart(_ id: TerminalID, cols: UInt16, rows: UInt16, session: Session, project: Project) async throws -> TerminalInfo {
        try ensureRunning()
        guard cols > 0, rows > 0 else {
            throw ProtocolError(code: .invalidRequest, message: "Terminal size must be at least 1x1")
        }
        guard let entry = entries[id], !entry.closing, entry.sessionID == session.id else { throw Self.noSuchTerminal(id) }
        guard entry.info.state == .exited else {
            throw ProtocolError(code: .invalidRequest, message: "\(entry.info.name) is still running")
        }
        let config = await configs.config(for: project)
        var info = entry.info
        // Only a preset's command is ever run, as it says now: a stored `command` is for display.
        var command: String?
        if let name = info.preset {
            guard let match = config.terminals.first(where: { $0.name == name }) else {
                throw ProtocolError(code: .invalidRequest, message: "No terminal preset named \(name) anymore")
            }
            command = match.command
        }
        info.command = command
        // A restarted panel run is the person's shell now: its button makes a new terminal next time (#1425).
        info.panelRun = nil
        let workspace = session.workspace(in: project)
        info.cwd = workspace.path
        return try await relaunch(
            info, in: workspace, size: PTYSize(cols: cols, rows: rows), marker: Self.restartedMarker, session: session, project: project, config: config)
    }

    /// Starts `info`'s command (nil: a shell) again in its exited terminal `info.id`, in `directory`, keeping its scrollback.
    private func relaunch(
        _ info: TerminalInfo, in directory: URL, size: PTYSize, marker: String, session: Session, project: Project, config: ResolvedConfig
    ) async throws -> TerminalInfo {
        var info = info
        let id = info.id, cols = size.cols, rows = size.rows
        try Self.requireDirectory(directory)
        let base = await environment()
        let configuration = ptyConfiguration(
            command: info.command, environment: await launchEnvironment(base, session: session, project: project, config: config), workspace: directory,
            size: size
        )
        info.state = .running
        info.exitCode = nil
        info.signal = nil
        info.restoredAt = nil
        let running = info

        // On disk before the shell starts, as in `open`.
        try await typed {
            try await store.updateSession(session.id, durable: true) { session in
                guard let index = session.terminals.firstIndex(where: { $0.id == id }) else { return }
                session.terminals[index] = running
            }
        }
        // Everything above suspended: a close, a shutdown or a concurrent restart may have got here first. From this check
        // to the new entry being registered nothing suspends.
        try ensureRunning()
        guard let current = entries[id], !current.closing else { throw Self.noSuchTerminal(id) }
        guard current.info.state == .exited else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.info.name) is still running")
        }
        hub.resume(id)
        // The new shell never got the old one's input (typing provenance, #491).
        typists.forget(id)
        current.mirror?.resize(columns: cols, rows: rows, answering: false)
        appendOwn(Data(marker.utf8), to: id)
        do {
            try launch(running, in: session.id, projectID: session.projectID, configuration, mirror: current.mirror)
        } catch {
            hub.finish(id, .exited)
            await recordLaunchFailure(of: id, in: session.id)
            throw ProtocolError(code: .launchFailed, message: "Couldn't start \(configuration.executable.lastPathComponent): \(error)")
        }
        startFlushing()
        return running
    }

    private static func requireDirectory(_ url: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ProtocolError(code: .launchFailed, message: "The folder \(url.path) doesn't exist")
        }
    }

    // MARK: Panel runs

    /// What `terminal.run` found (#1425).
    enum PanelRun: Sendable {
        /// Started anew, or rerun in the exited terminal of the same tab and name.
        case started(TerminalInfo)
        /// That terminal's command still runs (nil: it is still starting from another click): nothing started.
        case busy(TerminalInfo?)
    }

    /// `terminal.run` from a panel tab: `command` by the login shell (`-c`) in `directory`, in the session's terminal
    /// linked to `link` (same tab and name) once it exited, else a new one named `name`. Stored without a preset, so a
    /// Restart is a plain shell and a restore never runs it again (`exited(127)`). `SessionManager` calls this under the
    /// session's terminal guard.
    func runForPanel(
        _ command: String, name: String, link: PanelRunLink, in directory: URL, session: Session, project: Project
    ) async throws -> PanelRun {
        try ensureRunning()
        let config = await configs.config(for: project)
        // From the lookup to the insert nothing suspends: one click starts the run, any other meanwhile is busy.
        let key = "\(link.tabID)\u{0}\(link.name)"
        guard !startingPanelRuns.contains(key) else { return .busy(nil) }
        let linked = entries.values.first {
            $0.sessionID == session.id && !$0.closing && $0.info.panelRun?.tabID == link.tabID && $0.info.panelRun?.name == link.name
        }
        if let linked, linked.info.state != .exited { return .busy(linked.info) }
        startingPanelRuns.insert(key)
        defer { startingPanelRuns.remove(key) }
        guard let linked else {
            guard session.terminals.count < TerminalLaunch.maxTerminalsPerSession else { throw Self.tooMany(session) }
            return .started(try await start(
                name: name, command: command, preset: nil, size: Self.panelRunSize, session: session, project: project, config: config,
                directory: directory, panelRun: link))
        }
        var info = linked.info
        info.command = command
        info.preset = nil
        info.cwd = directory.path
        info.panelRun = link
        return .started(try await relaunch(
            info, in: directory, size: linked.size, marker: Self.rerunMarker, session: session, project: project, config: config))
    }

    /// A panel run's first size, as the Setup terminal's: the first client to attach resizes it.
    static let panelRunSize = PTYSize(cols: 120, rows: 32)

    /// A restart whose shell wouldn't start leaves the terminal exited again, as it was.
    private func recordLaunchFailure(of id: TerminalID, in sessionID: SessionID) async {
        do {
            try await store.updateSession(sessionID) { session in
                guard let index = session.terminals.firstIndex(where: { $0.id == id }) else { return }
                session.terminals[index].state = .exited
                session.terminals[index].exitCode = 127
                session.terminals[index].signal = nil
            }
        } catch {
            Self.logger.error("Couldn't record failed restart of \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        entries[id]?.info.state = .exited
    }

    // MARK: Exit

    private func watch(_ id: TerminalID, _ process: PTYProcess, scanner: OSCNotificationScanner, probe: ForegroundProgramProbe) async {
        let termination = await process.waitForExit()
        probe.cancel()
        // A partial OSC left by the dead process must not outlive it.
        scanner.reset()
        await recordExit(of: id, termination)
    }

    /// Records a natural exit. A terminal that is being closed, or a daemon that is stopping, records nothing; the
    /// store update only changes a terminal that is still `running` in its session, so it can't bring back a closed one.
    private func recordExit(of id: TerminalID, _ termination: Termination) async {
        guard !shuttingDown, var entry = entries[id], !entry.closing else {
            resumeExitWaiters(id, nil)
            return
        }
        switch termination {
        case let .exited(code): entry.info.exitCode = code
        case let .signaled(signal): entry.info.signal = signal
        }
        entry.info.state = .exited
        entry.info.program = nil
        entries[id] = entry
        entry.mirror?.setReplyTarget(nil)
        await flushNow()
        let exitCode = entry.info.exitCode, signal = entry.info.signal
        do {
            try await store.updateSession(entry.sessionID) { session in
                guard let index = session.terminals.firstIndex(where: { $0.id == id }), session.terminals[index].state == .running else { return }
                session.terminals[index].state = .exited
                session.terminals[index].exitCode = exitCode
                session.terminals[index].signal = signal
                session.terminals[index].program = nil
            }
        } catch {
            Self.logger.error("Couldn't record exit of terminal \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        if entries[id]?.closing == false, !shuttingDown { hub.finish(id, .exited) }
        resumeExitWaiters(id, entries[id]?.closing == false ? exitCode : nil)
        // `close: onSuccess` of the run that just ended (#1425). Not from here: closing awaits this watcher.
        if exitCode == 0, entries[id]?.info.panelRun?.closeOnSuccess == true {
            Task { await self.closeIfStillExited(id) }
        }
    }

    /// Closes `id` unless a click reran it since its exit.
    private func closeIfStillExited(_ id: TerminalID) async {
        guard let entry = entries[id], !entry.closing, entry.info.state == .exited else { return }
        try? await close(id)
    }

    // MARK: Close

    func close(_ id: TerminalID) async throws {
        guard entries[id]?.closing == false else {
            // Not running here (never opened by this daemon run, or already being closed): drop a stale stored entry.
            // First, synchronously: a restore that hasn't started this terminal yet must skip it.
            if entries[id] == nil { pendingRestore.remove(id) }
            guard entries[id] == nil, let session = await store.session(containingTerminal: id) else {
                throw ProtocolError(code: .notFound, message: "No such terminal \(id)")
            }
            try await typed { try await store.updateSession(session.id) { $0.terminals.removeAll { $0.id == id } } }
            hub.remove(id)
            if let scrollback = scrollbackStore(session.projectID) {
                await BlockingIO.runToCompletion { scrollback.remove(id) }
            }
            return
        }
        try await teardown(id)
    }

    /// Terminates and removes these terminals (archive). Failures to persist are logged; the processes are gone regardless.
    func stop(_ ids: [TerminalID]) async {
        // Synchronously, before anything suspends: a restore that hasn't started these yet must skip them.
        for id in ids where entries[id] == nil { pendingRestore.remove(id) }
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask {
                    do { try await self.close(id) } catch {
                        Self.logger.error("Couldn't stop terminal \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
    }

    /// Kills these terminals' processes but leaves them listed: the watcher records each exit as usual (`exited`, scrollback
    /// kept) and clients see the stream end. Archive uses it to quiesce a workspace before it knows the archive will go
    /// through; `stop` removes the terminals once it has.
    func halt(_ ids: [TerminalID]) async {
        // Synchronously, before anything suspends: a restore that hasn't started these yet must skip them.
        for id in ids where entries[id] == nil { pendingRestore.remove(id) }
        let live = ids.compactMap { entries[$0] }.filter { !$0.closing }
        await withTaskGroup(of: Void.self) { group in
            for entry in live {
                group.addTask {
                    await entry.process?.terminate()
                    await entry.watcher?.value
                }
            }
        }
    }

    /// Marks the entry closing (synchronously, so the watcher records nothing), removes it from its session, kills its
    /// process group, and drops the channel. A persistence failure is rethrown only after the process is gone.
    private func teardown(_ id: TerminalID) async throws {
        guard var entry = entries[id] else { return }
        entry.closing = true
        entries[id] = entry
        #if DEBUG
        await afterClosing?()
        #endif
        var failure: (any Error)?
        do {
            try await store.updateSession(entry.sessionID) { $0.terminals.removeAll { $0.id == id } }
        } catch {
            failure = error
        }
        await entry.process?.terminate()
        await entry.watcher?.value
        resumeExitWaiters(id, nil)
        // The entry goes before the file: no later flush picks the terminal up, and a write already running sees it gone
        // when it lands and removes the file again (`write`), so removal wins.
        hub.remove(id)
        entries[id] = nil
        flushed[id] = nil
        observed[id] = nil
        dirtySince[id] = nil
        mirrorSeen[id] = nil
        entry.mirror?.setReplyTarget(nil)
        alerts.limiter.forget(id)
        typists.forget(id)
        if let scrollback = entry.scrollback {
            await BlockingIO.runToCompletion { scrollback.remove(id) }
        }
        if let failure { throw Self.protocolError(failure) }
    }

    /// Stops every terminal's process without recording anything: sessions keep saying `running` on disk, as after a crash.
    /// The hub is left alone; the daemon is exiting.
    func shutdown() async {
        shuttingDown = true
        flushTask?.cancel()
        flushTask = nil
        pendingRestore.removeAll()
        for id in Array(exitWaiters.keys) { resumeExitWaiters(id, nil) }
        // A local file write per terminal, bounded in total so it can't eat the shutdown deadline.
        await flushNow(deadline: ContinuousClock.now + Self.shutdownFlushBudget)
        let all = Array(entries.values)
        await withTaskGroup(of: Void.self) { group in
            for entry in all {
                group.addTask {
                    await entry.process?.terminate()
                    await entry.watcher?.value
                }
            }
        }
    }

    // MARK: Clients

    func resize(_ id: TerminalID, cols: UInt16, rows: UInt16) throws {
        guard let entry = entries[id], !entry.closing else { throw Self.noSuchTerminal(id) }
        guard cols > 0, rows > 0 else { throw ProtocolError(code: .invalidRequest, message: "Terminal size must be at least 1x1") }
        guard entry.info.state == .running, let process = entry.process, process.termination == nil else {
            throw ProtocolError(code: .invalidRequest, message: "\(entry.info.name) has exited")
        }
        let size = PTYSize(cols: cols, rows: rows)
        do {
            try process.resize(size)
        } catch {
            throw ProtocolError(code: .invalidRequest, message: "Couldn't resize \(entry.info.name): \(error)")
        }
        entries[id]?.size = size
        entry.mirror?.resize(columns: cols, rows: rows, answering: hub.answeringCount(id) == 0)
    }

    /// `answersQueries`: the client is older than `ProtocolVersion.terminalSnapshot` (byte replay, answers its own
    /// queries); else it gets the mirror's VT snapshot and the daemon answers (#1386).
    func startAttach(_ id: TerminalID, answersQueries: Bool) throws -> TerminalAttachment {
        guard let entry = entries[id], !entry.closing,
              let replay = hub.subscribe(id, answersQueries: answersQueries, pendingLimit: subscriberPendingLimit)
        else { throw Self.noSuchTerminal(id) }
        let hub = hub, subscriber = replay.subscriber
        let detach: @Sendable () -> Void = { hub.unsubscribe(subscriber, from: id) }
        let snapshot = replay.snapshot != nil
        return TerminalAttachment(
            info: entry.info, cols: entry.size.cols, rows: entry.size.rows,
            replayStart: snapshot ? 0 : replay.replayStart, replay: replay.replay, replayEnd: snapshot ? 0 : replay.replayEnd,
            liveStart: replay.replayEnd, snapshot: snapshot, subscriber: subscriber, detach: detach, pendingSnapshot: replay.snapshot
        )
    }

    /// Queues `bytes` as the terminal's input, recording `typist` once it is queued (#491). False when the terminal is
    /// gone, has exited, or its input buffer is full.
    func write(_ bytes: Data, to id: TerminalID, by typist: Typist) -> Bool {
        guard let entry = entries[id], !entry.closing, entry.info.state == .running else { return false }
        guard entry.process?.send(bytes) == true else { return false }
        typists.typed(id, by: typist)
        // A program that ended without printing (or started silently) shows up once the person types.
        entry.probe?.poke()
        return true
    }

    /// The terminals among `ids` running a job that stopping them would cut short (#836): a preset command
    /// still running, or a shell with a foreground job. An idle shell, an exited or closing terminal runs none.
    func runningJobs(_ ids: [TerminalID]) -> [TerminalInfo] {
        ids.compactMap { id in
            guard let entry = entries[id], !entry.closing, entry.info.state == .running, let process = entry.process,
                  process.termination == nil
            else { return nil }
            let runsJob = entry.info.command != nil || process.hasForegroundJob
            return runsJob ? entry.info : nil
        }
    }

    /// Looks up the terminal's foreground program and publishes it when it changed (#1392). A shell at its prompt names
    /// nothing (`ForegroundProgram.names`); one that exec'd a program is that program. Only a still-running terminal in
    /// its session is updated, so a late check can't outlive the exit; the entry follows the store, so a failed write is
    /// retried by the next check.
    private func refreshProgram(_ id: TerminalID) async {
        guard let entry = entries[id], !entry.closing, entry.info.state == .running, let process = entry.process,
              process.termination == nil
        else { return }
        let names = process.foregroundGroup.flatMap(programReader).flatMap(TerminalProgram.bounded)
        guard names != entry.info.program else { return }
        do {
            try await store.updateSession(entry.sessionID) { session in
                guard let index = session.terminals.firstIndex(where: { $0.id == id }), session.terminals[index].state == .running else { return }
                session.terminals[index].program = names
            }
        } catch {
            Self.logger.error("Couldn't record the program of terminal \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        guard let current = entries[id], !current.closing, current.info.state == .running else { return }
        entries[id]?.info.program = names
    }

    /// Process roots of every session's running terminals for port attribution (#257): the shell pid, sourced to
    /// the terminal; sorted by pid. Exited or closing terminals have none (their pid
    /// may be reused); sessions without a running terminal are absent.
    func processesBySession() -> [SessionID: [SessionRoot]] {
        var roots: [SessionID: [SessionRoot]] = [:]
        for entry in entries.values {
            guard !entry.closing, entry.info.state == .running, let process = entry.process, process.termination == nil
            else { continue }
            roots[entry.sessionID, default: []].append(SessionRoot(pid: process.pid, source: .terminal(entry.info.id)))
        }
        return roots.mapValues { $0.sorted { $0.pid < $1.pid } }
    }

    private static func noSuchTerminal(_ id: TerminalID) -> ProtocolError {
        ProtocolError(code: .notFound, message: "No such terminal \(id)")
    }

    // MARK: Mirrors (ADR 0049, #1385)

    /// A mirror for a new or restored terminal in `session`'s theme; nil (logged) if libghostty-vt refused it.
    private func makeMirror(_ size: PTYSize, session: SessionID) -> TerminalMirror? {
        do {
            return try TerminalMirror(columns: size.cols, rows: size.rows, theme: themes[session] ?? .default)
        } catch {
            Self.logger.error("Couldn't make a terminal mirror: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The daemon's own text (preamble, markers, restore failures): shown and mirrored, never scanned, never answered.
    private func appendOwn(_ data: Data, to id: TerminalID) {
        hub.append(data, to: id)
    }

    /// The appearance `params.sessionID`'s terminals are shown in: its mirrors report it from now on, and a program that
    /// asked for colour scheme changes (mode 2031) is told when no client is attached to answer it.
    func setTheme(_ params: TerminalThemeParams) {
        let theme = TerminalMirrorTheme(params)
        themes[params.sessionID] = theme
        for (id, entry) in entries where entry.sessionID == params.sessionID && !entry.closing {
            entry.mirror?.apply(theme, answering: hub.answeringCount(id) == 0)
        }
    }

    /// Forgets the session's theme (archive).
    func forgetTheme(of session: SessionID) {
        themes[session] = nil
    }

    /// The resident bytes of the mirrors of `sessions`' terminals.
    func mirrorMemory(of sessions: Set<SessionID>) async -> Int64 {
        let mirrors = entries.values.filter { sessions.contains($0.sessionID) }.compactMap(\.mirror)
        var total: UInt64 = 0
        for mirror in mirrors { total += await mirror.residentBytes() }
        return Int64(clamping: total)
    }

    /// The tick's mirror pass: a terminal whose output didn't move for a whole tick has its scrollback compressed (a no-op
    /// when nothing changed since its last compression).
    fileprivate func compressQuietMirrors() async {
        var quiet: [TerminalMirror] = []
        for (id, entry) in entries where !entry.closing {
            guard let mirror = entry.mirror, let end = hub.endOffset(id) else { continue }
            if mirrorSeen[id] == end { quiet.append(mirror) }
            mirrorSeen[id] = end
        }
        for mirror in quiet { _ = await mirror.compressIfChanged() }
    }
}

#if DEBUG
extension TerminalSupervisor {
    func setAfterPersistForTesting(_ hook: (@Sendable () async -> Void)?) { afterPersist = hook }
    func flushForTesting() async { await flushNow() }
    /// Pauses or resumes the terminal's PTY writer, so its input queue can't drain between frames.
    func setWriterPausedForTesting(_ id: TerminalID, _ paused: Bool) { entries[id]?.process?.setWriterPaused(paused) }
    func setAfterRestoreQueuedForTesting(_ hook: (@Sendable () async -> Void)?) { afterRestoreQueued = hook }
    func setAfterClosingForTesting(_ hook: (@Sendable () async -> Void)?) { afterClosing = hook }
    func mirrorForTesting(_ id: TerminalID) -> TerminalMirror? { entries[id]?.mirror }
    func themeForTesting(_ session: SessionID) -> TerminalMirrorTheme? { themes[session] }
}
#endif

// MARK: Scrollback persistence and restore

extension TerminalSupervisor {
    static let flushInterval: Duration = .seconds(5)
    /// A terminal that never goes quiet (`tail -f`) is still written at least this often.
    static let flushMaxStaleness: Duration = .seconds(60)
    static let shutdownFlushBudget: Duration = .seconds(2)
    /// Each starts with `TerminalModeReset`: the program before it may have died with its modes on.
    static let restoredMarker = TerminalModeReset.sequence + "\r\n\u{1B}[2m[percolator: daemon restarted, terminal restored]\u{1B}[0m\r\n"
    static let restartedMarker = TerminalModeReset.sequence + "\r\n\u{1B}[2m[percolator: terminal restarted]\u{1B}[0m\r\n"
    /// Between a panel run's runs (#1425).
    static let rerunMarker = TerminalModeReset.sequence + "\r\n\u{1B}[2m[percolator: run again]\u{1B}[0m\r\n"

    fileprivate func scrollbackStore(_ projectID: ProjectID) -> ScrollbackStore? {
        paths.map { ScrollbackStore(directory: $0.projectDirectory(projectID).appending(path: "terminals", directoryHint: .isDirectory)) }
    }

    fileprivate typealias ScrollbackJob = (id: TerminalID, store: ScrollbackStore, endOffset: UInt64, data: Data)

    /// Writes the scrollback of every terminal whose stream moved since its last flush (exit, shutdown), after any write in
    /// flight (its terminals still count as dirty until it lands); no write starts once `deadline` passed. A failed write
    /// is logged and retried next time.
    fileprivate func flushNow(deadline: ContinuousClock.Instant? = nil) async {
        var jobs: [ScrollbackJob] = []
        for (id, entry) in entries where !entry.closing {
            guard let store = entry.scrollback, let snapshot = hub.snapshot(id), flushed[id] != snapshot.endOffset else { continue }
            jobs.append((id, store, snapshot.endOffset, snapshot.data))
        }
        guard !jobs.isEmpty else {
            _ = await inFlightWrites?.value
            return
        }
        await write(jobs, deadline: deadline)
    }

    /// The periodic tick. Writes a dirty terminal only once its stream was quiet for a whole tick, or after `flushMaxStaleness`
    /// of continuous output, so a chatty terminal costs one ring rewrite a minute rather than one per tick.
    fileprivate func flushIdle() async {
        guard inFlightWrites == nil else { return }
        let instant = flushElapsed()
        var jobs: [ScrollbackJob] = []
        for (id, entry) in entries where !entry.closing {
            guard let store = entry.scrollback, let snapshot = hub.snapshot(id), flushed[id] != snapshot.endOffset else {
                observed[id] = nil
                dirtySince[id] = nil
                continue
            }
            let since = dirtySince[id] ?? instant
            dirtySince[id] = since
            let quiet = observed[id] == snapshot.endOffset
            observed[id] = snapshot.endOffset
            if quiet || instant - since >= flushMaxStaleness { jobs.append((id, store, snapshot.endOffset, snapshot.data)) }
        }
        await write(jobs)
    }

    /// Rings are copied on the actor, files written on the I/O queue (#649), so terminal requests aren't stalled behind
    /// disk I/O. Writes run one after another: each waits for the one in flight (`inFlightWrites`, the newest) inside its
    /// own task, never in a loop on the actor (a finished task's `.value` doesn't suspend, so such a loop never lets the
    /// owner clear the field). A terminal closed while its write ran has its file removed again: removal wins.
    private func write(_ jobs: [ScrollbackJob], deadline: ContinuousClock.Instant? = nil) async {
        guard !jobs.isEmpty else { return }
        let previous = inFlightWrites
        // An unstructured task nothing cancels: `BlockingIO.run` throws only for a cancelled caller.
        let writes = Task { [jobs] () -> [TerminalID: UInt64] in
            _ = await previous?.value
            return (try? await BlockingIO.run {
                var done: [TerminalID: UInt64] = [:]
                for job in jobs {
                    if let deadline, ContinuousClock.now >= deadline { break }
                    do {
                        try job.store.write(job.id, endOffset: job.endOffset, data: job.data)
                        done[job.id] = job.endOffset
                    } catch {
                        Self.logger.error("Couldn't save scrollback of \(job.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }
                return done
            }) ?? [:]
        }
        inFlightWrites = writes
        let done = await writes.value
        if inFlightWrites == writes { inFlightWrites = nil }
        for (id, endOffset) in done {
            guard let entry = entries[id], !entry.closing else {
                // Closed while the write ran: removal wins.
                if let store = jobs.first(where: { $0.id == id })?.store {
                    await BlockingIO.runToCompletion { store.remove(id) }
                }
                continue
            }
            flushed[id] = max(flushed[id] ?? 0, endOffset)
            observed[id] = nil
            dirtySince[id] = nil
        }
    }

    fileprivate func startFlushing() {
        // Runs without `paths` too: the tick also compresses quiet mirrors.
        guard flushTask == nil, !shuttingDown else { return }
        let interval = flushInterval
        let clock = flushClock
        flushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await clock.sleep(for: interval)
                if Task.isCancelled { return }
                await self?.flushIdle()
                await self?.compressQuietMirrors()
            }
        }
    }

    /// For every non-archived session's terminal: reload its scrollback, mark the restart, and start a new shell for the
    /// ones that were `running` (same id and workspace, its preset's command, 80x24 until a client resizes). A terminal
    /// with a command but no preset, whose workspace is gone (a missing session's, say) or whose shell won't start becomes `exited(127)` with the reason in
    /// its scrollback. Exited terminals keep their scrollback and aren't respawned. Run it before clients can connect.
    func restoreAll() async {
        guard !shuttingDown else { return }
        var work: [(session: SessionID, terminal: TerminalID)] = []
        var stalePrograms: [SessionID] = []
        for session in await store.snapshot.sessions where session.status != .archived {
            for terminal in session.terminals where entries[terminal.id] == nil { work.append((session.id, terminal.id)) }
            if session.terminals.contains(where: { $0.program != nil && entries[$0.id] == nil }) { stalePrograms.append(session.id) }
        }
        // A program the previous daemon left behind (it never clears one on shutdown) is no longer running (#1392).
        let live = Set(entries.keys)
        for sessionID in stalePrograms {
            do {
                try await store.updateSession(sessionID) { session in
                    for index in session.terminals.indices where !live.contains(session.terminals[index].id) {
                        session.terminals[index].program = nil
                    }
                }
            } catch {
                Self.logger.error("Couldn't clear the programs of \(sessionID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        pendingRestore.formUnion(work.map(\.terminal))
        #if DEBUG
        await afterRestoreQueued?()
        #endif
        var context = RestoreContext()
        for item in work { await restore(item.terminal, in: item.session, &context) }
        startFlushing()
    }

    /// What `restoreAll` resolves once instead of per terminal: each project's config and the shell environment.
    private struct RestoreContext {
        var configs: [ProjectID: ResolvedConfig] = [:]
        var environment: [String: String]?
    }

    /// The project's config and the shell environment, each resolved once per `restoreAll` (cached in `context`).
    private func restoreInputs(for project: Project, _ context: inout RestoreContext) async -> (ResolvedConfig, [String: String]) {
        let config: ResolvedConfig
        if let known = context.configs[project.id] {
            config = known
        } else {
            config = await configs.config(for: project)
            context.configs[project.id] = config
        }
        if let known = context.environment { return (config, known) }
        let base = await environment()
        context.environment = base
        return (config, base)
    }

    private func restore(_ id: TerminalID, in sessionID: SessionID, _ context: inout RestoreContext) async {
        guard pendingRestore.contains(id) else { return }
        // Everything that suspends comes first; from the `pendingRestore` check to the entry being registered nothing does,
        // so a close or shutdown either happened already (and the check fails) or finds the entry.
        guard let session = await store.session(sessionID), session.status != .archived,
              let stored = session.terminals.first(where: { $0.id == id }) else {
            pendingRestore.remove(id)
            return
        }
        let project = await store.project(session.projectID)
        var configuration: PTYConfiguration?
        var failure: String?
        var info = stored
        info.program = nil
        let workspace = project.map { session.workspace(in: $0) }
        if info.state == .running {
            var isDirectory: ObjCBool = false
            if let project, let workspace, FileManager.default.fileExists(atPath: workspace.path, isDirectory: &isDirectory), isDirectory.boolValue {
                let (config, base) = await restoreInputs(for: project, &context)
                // Only a preset's command is ever run, as it says now: a stored `command` is for display.
                var command: String?
                if let name = info.preset {
                    if let match = config.terminals.first(where: { $0.name == name }) {
                        command = match.command
                    } else {
                        failure = "the terminal preset \(name) no longer exists"
                    }
                } else if info.command != nil {
                    // No shell either: it would sit under the name of a program that isn't running.
                    failure = "its command is never run again"
                }
                if failure == nil {
                    info.command = command
                    configuration = ptyConfiguration(
                        command: command, environment: await launchEnvironment(base, session: session, project: project, config: config),
                        workspace: workspace, size: PTYSize(cols: 80, rows: 24)
                    )
                }
            } else {
                failure = "the workspace \(workspace?.path ?? info.cwd) doesn't exist"
            }
        }

        guard pendingRestore.remove(id) != nil, !shuttingDown else { return }
        let scrollback = scrollbackStore(session.projectID)
        let persisted = scrollback?.read(id)
        // Rebuilt from the persisted bytes, at the size restored shells start at; its old queries are never answered.
        // Fed before the channel opens, so an attach's snapshot is queued behind them.
        let mirror = makeMirror(PTYSize(cols: 80, rows: 24), session: session.id)
        if let persisted {
            if persisted.data.count > scrollbackCapacity {
                Self.logger.warning("Scrollback of \(id, privacy: .public) is \(persisted.data.count) bytes, over the \(self.scrollbackCapacity)-byte ring: keeping the newest")
            }
            mirror?.feed(persisted.data, answering: false)
            // `open` takes the offset of the first seed byte; the persisted one is the end.
            hub.open(id, capacity: scrollbackCapacity, endOffset: persisted.endOffset - UInt64(persisted.data.count), seed: persisted.data, mirror: mirror)
        } else {
            hub.open(id, capacity: scrollbackCapacity, mirror: mirror)
        }
        // Only a terminal that comes back to life is marked; an exited one would collect a marker per restart.
        if info.state == .running { appendOwn(Data(Self.restoredMarker.utf8), to: id) }

        if let configuration {
            do {
                info.restoredAt = now()
                try launch(info, in: session.id, projectID: session.projectID, configuration, mirror: mirror)
                await persistRestored(info, in: session.id)
                return
            } catch {
                failure = "couldn't start \(configuration.executable.lastPathComponent): \(error)"
            }
        }
        guard info.state == .running, let failure else {
            // Exited before the restart: keep the scrollback, run nothing.
            entries[id] = Entry(process: nil, sessionID: session.id, info: info, size: PTYSize(cols: 80, rows: 24), scrollback: scrollback, mirror: mirror, probe: nil)
            hub.finish(id, .exited)
            return
        }
        var exited = info
        exited.restoredAt = nil
        exited.state = .exited
        exited.exitCode = 127
        exited.signal = nil
        appendOwn(Data("[percolator: terminal not restored: \(failure)]\r\n".utf8), to: id)
        entries[id] = Entry(process: nil, sessionID: session.id, info: exited, size: PTYSize(cols: 80, rows: 24), scrollback: scrollback, mirror: mirror, probe: nil)
        hub.finish(id, .exited)
        do {
            try await store.updateSession(session.id) { session in
                guard let index = session.terminals.firstIndex(where: { $0.id == id }), session.terminals[index].state == .running else { return }
                session.terminals[index].state = .exited
                session.terminals[index].exitCode = 127
                session.terminals[index].signal = nil
            }
        } catch {
            Self.logger.error("Couldn't record failed restore of \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Records that the terminal came back (and which command it now runs). Failing to save only loses the flag.
    private func persistRestored(_ info: TerminalInfo, in sessionID: SessionID) async {
        do {
            try await store.updateSession(sessionID) { session in
                guard let index = session.terminals.firstIndex(where: { $0.id == info.id }), session.terminals[index].state == .running else { return }
                session.terminals[index].command = info.command
                session.terminals[index].restoredAt = info.restoredAt
            }
        } catch {
            Self.logger.error("Couldn't record restore of \(info.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
