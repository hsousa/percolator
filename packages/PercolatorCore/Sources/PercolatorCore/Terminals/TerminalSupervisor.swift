import Foundation
import os
import PercolatorProtocol

/// Supplies terminal streams for `terminal.subscribe` and takes input; implemented by `TerminalSupervisor`.
protocol TerminalAttaching: Sendable {
    func attach(_ id: TerminalID) async throws -> TerminalAttachment
    func write(_ bytes: Data, to id: TerminalID) async -> Bool
}

/// What a client gets when it attaches: the terminal's state, size, replay of the scrollback and a subscriber for
/// every later byte. `detach` stops the subscription and is safe to call more than once.
struct TerminalAttachment: Sendable {
    let info: TerminalInfo
    let cols: UInt16
    let rows: UInt16
    let replayStart: UInt64
    let replay: Data
    let replayEnd: UInt64
    let subscriber: TerminalSubscriber
    let detach: @Sendable () -> Void
}

/// Owns every terminal's `PTYProcess`: opens them in a session's workspace, keeps the session's `terminals` in step
/// with what the processes do, and stops them on close, archive and shutdown.
/// Output goes to `hub`; session state goes through `StateStore`, which alone publishes state events.
actor TerminalSupervisor: TerminalAttaching {
    typealias EnvironmentProvider = @Sendable () async -> [String: String]

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "terminals")

    private struct Entry {
        let process: PTYProcess
        let sessionID: SessionID
        var info: TerminalInfo
        var size: PTYSize
        var closing = false
        var watcher: Task<Void, Never>?
    }

    nonisolated let hub = TerminalOutputHub()
    private let store: StateStore
    private let configs: ProjectConfigs
    private let environment: EnvironmentProvider
    private let shell: URL
    private let registry: ProcessGroupRegistry
    private let scrollbackCapacity: Int
    private let subscriberPendingLimit: Int
    private let now: @Sendable () -> Date
    private var entries: [TerminalID: Entry] = [:]
    private var shuttingDown = false
    /// Test seam: runs after a terminal is persisted and before the shutdown re-check, where `open` can be overtaken.
    var afterPersist: (@Sendable () async -> Void)?

    init(
        store: StateStore,
        configs: ProjectConfigs,
        environment: @escaping EnvironmentProvider,
        shell: URL = URL(filePath: ShellEnvironment.loginShell()),
        registry: ProcessGroupRegistry = .shared,
        scrollbackCapacity: Int = TerminalOutputHub.defaultScrollbackCapacity,
        subscriberPendingLimit: Int = TerminalOutputHub.defaultPendingLimit,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.configs = configs
        self.environment = environment
        self.shell = shell
        self.registry = registry
        self.scrollbackCapacity = scrollbackCapacity
        self.subscriberPendingLimit = subscriberPendingLimit
        self.now = now
    }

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
        let workspace = AgentSupervisor.workspace(of: session, in: project)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workspace.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ProtocolError(code: .launchFailed, message: "The workspace \(workspace.path) doesn't exist")
        }
        let base = await environment()
        let configuration = PTYConfiguration(
            executable: shell,
            arguments: TerminalLaunch.arguments(command: preset?.command),
            environment: TerminalLaunch.environment(base: base, config: config),
            currentDirectory: workspace,
            size: PTYSize(cols: params.cols, rows: params.rows)
        )
        let info = TerminalInfo(
            id: TerminalID(host: session.id.host),
            name: preset?.name ?? shell.lastPathComponent,
            command: preset?.command,
            cwd: workspace.path,
            state: .running,
            createdAt: now()
        )
        let id = info.id

        // On disk before the shell starts, so a crash right after the spawn still knows about it. The limit and the
        // session's state are checked again inside the store: `session` is the caller's copy.
        let stored = try await typed {
            try await store.updateSession(session.id) { session in
                guard session.status != .archived, session.terminals.count < TerminalLaunch.maxTerminalsPerSession else { return }
                session.terminals.append(info)
            }
        }
        guard stored.terminals.contains(where: { $0.id == id }) else {
            if stored.status == .archived { throw ProtocolError(code: .invalidRequest, message: "\(stored.name) is archived") }
            throw Self.tooMany(stored)
        }

        await afterPersist?()
        // Shutdown may have run during the awaits above; it only stops processes that exist by now, so nothing may be
        // spawned after this check. Nothing suspends from here to the entry being registered.
        if shuttingDown {
            await unpersist(id, from: session.id)
            throw Self.shuttingDownError
        }
        hub.open(id, capacity: scrollbackCapacity)
        let process: PTYProcess
        do {
            process = try PTYProcess.launch(configuration, registry: registry) { [hub] data in hub.append(data, to: id) }
        } catch {
            hub.remove(id)
            await unpersist(id, from: session.id)
            throw ProtocolError(code: .launchFailed, message: "Couldn't start \(shell.lastPathComponent): \(error)")
        }
        entries[id] = Entry(process: process, sessionID: session.id, info: info, size: configuration.size)
        entries[id]?.watcher = Task { await self.watch(id, process) }
        return info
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

    // MARK: Exit

    private func watch(_ id: TerminalID, _ process: PTYProcess) async {
        let termination = await process.waitForExit()
        await recordExit(of: id, termination)
    }

    /// Records a natural exit. A terminal that is being closed, or a daemon that is stopping, records nothing; the
    /// store update only changes a terminal that is still `running` in its session, so it can't bring back a closed one.
    private func recordExit(of id: TerminalID, _ termination: Termination) async {
        guard !shuttingDown, var entry = entries[id], !entry.closing else { return }
        switch termination {
        case let .exited(code): entry.info.exitCode = code
        case let .signaled(signal): entry.info.signal = signal
        }
        entry.info.state = .exited
        entries[id] = entry
        let exitCode = entry.info.exitCode, signal = entry.info.signal
        do {
            try await store.updateSession(entry.sessionID) { session in
                guard let index = session.terminals.firstIndex(where: { $0.id == id }), session.terminals[index].state == .running else { return }
                session.terminals[index].state = .exited
                session.terminals[index].exitCode = exitCode
                session.terminals[index].signal = signal
            }
        } catch {
            Self.logger.error("Couldn't record exit of terminal \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        if entries[id]?.closing == false, !shuttingDown { hub.finish(id, .exited) }
    }

    // MARK: Close

    func close(_ id: TerminalID) async throws {
        guard entries[id]?.closing == false else {
            // Not running here (never opened by this daemon run, or already being closed): drop a stale stored entry.
            guard entries[id] == nil, let session = await store.session(containingTerminal: id) else {
                throw ProtocolError(code: .notFound, message: "No such terminal \(id)")
            }
            try await typed { try await store.updateSession(session.id) { $0.terminals.removeAll { $0.id == id } } }
            hub.remove(id)
            return
        }
        try await teardown(id)
    }

    /// Terminates and removes these terminals (archive). Failures to persist are logged; the processes are gone regardless.
    func stop(_ ids: [TerminalID]) async {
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

    /// Marks the entry closing (synchronously, so the watcher records nothing), removes it from its session, kills its
    /// process group, and drops the channel. A persistence failure is rethrown only after the process is gone.
    private func teardown(_ id: TerminalID) async throws {
        guard var entry = entries[id] else { return }
        entry.closing = true
        entries[id] = entry
        var failure: (any Error)?
        do {
            try await store.updateSession(entry.sessionID) { $0.terminals.removeAll { $0.id == id } }
        } catch {
            failure = error
        }
        await entry.process.terminate()
        await entry.watcher?.value
        hub.remove(id)
        entries[id] = nil
        if let failure { throw Self.protocolError(failure) }
    }

    /// Stops every terminal's process without recording anything: sessions keep saying `running` on disk, as after a crash.
    /// The hub is left alone; the daemon is exiting.
    func shutdown() async {
        shuttingDown = true
        let all = Array(entries.values)
        await withTaskGroup(of: Void.self) { group in
            for entry in all {
                group.addTask {
                    await entry.process.terminate()
                    await entry.watcher?.value
                }
            }
        }
    }

    // MARK: Clients

    func resize(_ id: TerminalID, cols: UInt16, rows: UInt16) throws {
        guard let entry = entries[id], !entry.closing else { throw Self.noSuchTerminal(id) }
        guard cols > 0, rows > 0 else { throw ProtocolError(code: .invalidRequest, message: "Terminal size must be at least 1x1") }
        guard entry.info.state == .running, entry.process.termination == nil else {
            throw ProtocolError(code: .invalidRequest, message: "\(entry.info.name) has exited")
        }
        let size = PTYSize(cols: cols, rows: rows)
        do {
            try entry.process.resize(size)
        } catch {
            throw ProtocolError(code: .invalidRequest, message: "Couldn't resize \(entry.info.name): \(error)")
        }
        entries[id]?.size = size
    }

    func attach(_ id: TerminalID) throws -> TerminalAttachment {
        guard let entry = entries[id], !entry.closing, let replay = hub.subscribe(id, pendingLimit: subscriberPendingLimit) else { throw Self.noSuchTerminal(id) }
        let hub = hub, subscriber = replay.subscriber
        return TerminalAttachment(
            info: entry.info, cols: entry.size.cols, rows: entry.size.rows,
            replayStart: replay.replayStart, replay: replay.replay, replayEnd: replay.replayEnd,
            subscriber: subscriber, detach: { hub.unsubscribe(subscriber, from: id) }
        )
    }

    /// Queues `bytes` as the terminal's input. False when the terminal is gone, has exited, or its input buffer is full.
    func write(_ bytes: Data, to id: TerminalID) -> Bool {
        guard let entry = entries[id], !entry.closing, entry.info.state == .running else { return false }
        return entry.process.send(bytes)
    }

    private static func noSuchTerminal(_ id: TerminalID) -> ProtocolError {
        ProtocolError(code: .notFound, message: "No such terminal \(id)")
    }
}

extension TerminalSupervisor {
    func setAfterPersistForTesting(_ hook: (@Sendable () async -> Void)?) { afterPersist = hook }
}
