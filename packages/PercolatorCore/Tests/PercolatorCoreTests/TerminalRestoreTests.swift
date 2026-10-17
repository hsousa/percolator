import Darwin
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Reads a terminal's client stream sequentially (replay first, then live bytes).
private struct StreamReader {
    var iterator: AsyncStream<TerminalEvent>.Iterator
    var bytes = Data()
    var ended: TerminalNoticeKind?
    private var consumed = 0

    init(_ events: AsyncStream<TerminalEvent>) { iterator = events.makeAsyncIterator() }

    private mutating func pull() async -> Bool {
        switch await iterator.next() {
        case .output(let data)?: bytes.append(data); return true
        case .ended(let kind)?: ended = kind; return true
        case nil: return false
        }
    }

    mutating func until(_ text: String) async -> Bool {
        while true {
            let unread = String(decoding: bytes.dropFirst(consumed), as: UTF8.self)
            if let range = unread.range(of: text) {
                consumed += unread[..<range.upperBound].utf8.count
                return true
            }
            if ended != nil { return false }
            if !(await pull()) { return false }
        }
    }

    mutating func atLeast(_ count: Int) async -> Bool {
        while bytes.count < count {
            if ended != nil { return false }
            if !(await pull()) { return false }
        }
        return true
    }

    mutating func drain() async { while await pull() {} }

    var text: String { String(decoding: bytes, as: UTF8.self) }

    /// The shell's pid, read with the fake shell's `pid` command.
    mutating func pid(_ client: DaemonClient, _ id: TerminalID) async throws -> Int? {
        try await client.sendInput(Data("pid\necho PIDEND\n".utf8), to: id)
        let before = bytes.count
        guard await until("PIDEND") else { return nil }
        return String(decoding: bytes.dropFirst(before), as: UTF8.self)
            .split(whereSeparator: \.isNewline).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.first
    }
}

/// One `PERCOLATOR_HOME` that daemons start and stop over, like restarts of the real one.
private struct Rig {
    let temp: TempDir
    let paths: PercolatorPaths
    let repo: URL
    let shell: FakeShell

    static func make() async throws -> Rig {
        let temp = try TempDir()
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let shellDirectory = temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        return Rig(
            temp: temp, paths: PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory)),
            repo: repo, shell: try FakeShell(directory: shellDirectory)
        )
    }

    /// A started daemon with its own private registry.
    func start(ledger: ProcessGroupLedger? = nil) async throws -> (daemon: Daemon, registry: ProcessGroupRegistry) {
        let registry = ProcessGroupRegistry()
        let home = temp.url.path
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin", "HOME": home] },
            terminalShell: shell.executable, registry: registry, ledger: ledger
        )
        try await daemon.start()
        return (daemon, registry)
    }

    func connect() async throws -> (client: DaemonClient, welcome: Welcome) {
        try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
    }

    func session(_ client: DaemonClient, workspace: WorkspaceRequest = .root) async throws -> Session {
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
            throw ClientError.unexpectedResponse
        }
        guard case let .session(session) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "work", workspace: workspace))) else {
            throw ClientError.unexpectedResponse
        }
        return session
    }

    func scrollback(_ session: Session) -> ScrollbackStore {
        ScrollbackStore(directory: paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
    }

    /// The session as a new client sees it.
    func stored(_ client: DaemonClient, _ welcome: Welcome, _ id: SessionID) -> Session? {
        welcome.snapshot.sessions.first { $0.id == id }
    }
}

private func groupIsGone(_ group: pid_t) -> Bool { kill(-group, 0) != 0 && errno == ESRCH }

private func replay(_ client: DaemonClient, _ id: TerminalID) async throws -> (TerminalSubscription, StreamReader) {
    let (subscription, events) = try await client.subscribe(terminal: id)
    return (subscription, StreamReader(events))
}

@Suite(.serialized) struct TerminalRestoreTests {
    @Test(.timeLimit(.minutes(1)))
    func aRunningTerminalComesBackUnderTheSameIDWithItsScrollbackAMarkerAndANewShell() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let first = try await rig.start()
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        var (subscription, reader) = try await replay(client, info.id)
        #expect(await reader.until("READY"))
        try await client.sendInput(Data("echo before\n".utf8), to: info.id)
        #expect(await reader.until("before"))
        let oldPID = try #require(try await reader.pid(client, info.id))
        let firstRunEnd = subscription.replayEnd + UInt64(reader.bytes.count) - UInt64(subscription.replayEnd - subscription.replayStart)
        await client.close()
        await first.daemon.stop()
        #expect(rig.scrollback(session).read(info.id) != nil)

        let second = try await rig.start()
        defer { Task { await second.daemon.stop() } }
        let (client2, welcome) = try await rig.connect()
        defer { Task { await client2.close() } }
        let restored = try #require(welcome.snapshot.sessions.first { $0.id == session.id }?.terminals.first)
        #expect(restored.id == info.id)
        #expect(restored.state == .running)
        #expect(second.registry.live.count == 1)

        var (resubscription, again) = try await replay(client2, info.id)
        #expect(resubscription.replayEnd >= firstRunEnd)
        #expect(await again.until("before"))
        #expect(await again.until("terminal restored]"))
        #expect(await again.until("READY"))
        try await client2.sendInput(Data("echo after\n".utf8), to: info.id)
        #expect(await again.until("after"))
        let newPID = try #require(try await again.pid(client2, info.id))
        #expect(newPID != oldPID)
        #expect(second.registry.live.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aConfiguredCommandRunsAgainAndOffsetsContinue() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try FileManager.default.createDirectory(at: rig.paths.root, withIntermediateDirectories: true)
        try #"{"terminals": [{"name": "build", "command": "make all"}]}"#.write(to: rig.paths.configFile, atomically: true, encoding: .utf8)
        let first = try await rig.start()
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        let params = TerminalOpenParams(sessionID: session.id, preset: "build", cols: 80, rows: 24)
        guard case let .terminal(info) = try await client.request(.terminalOpen(params)) else { Issue.record("no terminal"); return }
        var (_, reader) = try await replay(client, info.id)
        #expect(await reader.until("RUN:make all"))
        #expect(await reader.until("READY"))
        await client.close()
        await first.daemon.stop()
        let persisted = try #require(rig.scrollback(session).read(info.id))
        #expect(persisted.endOffset >= UInt64(reader.bytes.count))

        let second = try await rig.start()
        defer { Task { await second.daemon.stop() } }
        let (client2, _) = try await rig.connect()
        defer { Task { await client2.close() } }
        var (subscription, again) = try await replay(client2, info.id)
        #expect(subscription.replayEnd >= persisted.endOffset + UInt64(TerminalSupervisor.restoredMarker.utf8.count))
        #expect(await again.until("RUN:make all"))
        #expect(await again.until("terminal restored]"))
        // The command ran once more, after the marker.
        #expect(await again.until("RUN:make all"))
        #expect(second.registry.live.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func anExitedTerminalStaysExitedKeepsItsScrollbackAndIsNotRespawned() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let first = try await rig.start()
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        var (_, reader) = try await replay(client, info.id)
        #expect(await reader.until("READY"))
        try await client.sendInput(Data("echo gone\nexit 3\n".utf8), to: info.id)
        await reader.drain()
        #expect(reader.ended == .exited)
        await client.close()
        await first.daemon.stop()

        let second = try await rig.start()
        defer { Task { await second.daemon.stop() } }
        let (client2, welcome) = try await rig.connect()
        defer { Task { await client2.close() } }
        let restored = try #require(welcome.snapshot.sessions.first { $0.id == session.id }?.terminals.first)
        #expect(restored.state == .exited)
        #expect(restored.exitCode == 3)
        #expect(second.registry.live.isEmpty)
        var (_, again) = try await replay(client2, info.id)
        await again.drain()
        #expect(again.text.contains("gone"))
        #expect(again.text.contains("terminal restored]"))
        #expect(again.ended == .exited)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingWorkspaceMakesTheTerminalExit127WithoutAProcess() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let first = try await rig.start()
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client, workspace: .newWorktree(branch: nil, baseRef: nil))
        guard case let .worktree(path, _, _, _) = session.workspace else { Issue.record("expected worktree"); return }
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        var (_, reader) = try await replay(client, info.id)
        #expect(await reader.until("READY"))
        await client.close()
        await first.daemon.stop()
        try FileManager.default.removeItem(atPath: path)

        let second = try await rig.start()
        defer { Task { await second.daemon.stop() } }
        let (client2, welcome) = try await rig.connect()
        defer { Task { await client2.close() } }
        let restored = try #require(welcome.snapshot.sessions.first { $0.id == session.id })
        #expect(restored.status == .missing)
        #expect(restored.terminals.first?.state == .exited)
        #expect(restored.terminals.first?.exitCode == 127)
        #expect(second.registry.live.isEmpty)
        var (_, again) = try await replay(client2, info.id)
        await again.drain()
        #expect(again.text.contains("READY"))
        #expect(again.text.contains("doesn't exist"))
        #expect(again.ended == .exited)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashLeftOrphanIsKilledBeforeTheRestoredShellStarts() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let first = try await rig.start()
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        var (_, reader) = try await replay(client, info.id)
        #expect(await reader.until("READY"))
        await client.close()
        await first.daemon.stop()

        // What a crash leaves: the ledger lists a live shell group, and sessions.json still says `running`.
        let ledgerFile = rig.temp.url.appending(path: "process-groups.json")
        let ledger = ProcessGroupLedger(url: ledgerFile)
        let orphanRegistry = ProcessGroupRegistry()
        orphanRegistry.observe(ledger)
        let orphan = try ManagedProcess.launch(ProcessConfiguration(
            executable: rig.shell.executable, arguments: [], environment: ["PATH": "/usr/bin:/bin"],
            currentDirectory: URL(fileURLWithPath: "/")
        ), registry: orphanRegistry)
        orphanRegistry.observe(nil)
        #expect(kill(-orphan.pid, 0) == 0)

        let second = try await rig.start(ledger: ProcessGroupLedger(url: ledgerFile))
        defer { Task { await second.daemon.stop() } }
        #expect(await TerminalProbe.eventually { groupIsGone(orphan.pid) })
        #expect(second.registry.live.count == 1)
        #expect(second.registry.live.contains(orphan.pid) == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func closeAndArchiveRemoveThePersistedScrollbackOfARestoredTerminal() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let first = try await rig.start()
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        let one = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let two = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        await client.close()
        await first.daemon.stop()
        let store = rig.scrollback(session)
        #expect(store.read(one.id) != nil)
        #expect(store.read(two.id) != nil)

        let second = try await rig.start()
        defer { Task { await second.daemon.stop() } }
        let (client2, _) = try await rig.connect()
        defer { Task { await client2.close() } }
        try await client2.closeTerminal(one.id)
        #expect(FileManager.default.fileExists(atPath: store.url(for: one.id).path) == false)
        #expect(FileManager.default.fileExists(atPath: store.url(for: two.id).path))
        let response = try await client2.request(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false)))
        guard case .session = response else { Issue.record("expected session, got \(response)"); return }
        #expect(FileManager.default.fileExists(atPath: store.url(for: two.id).path) == false)
    }

    // MARK: Supervisor level

    private func flushedOffset(_ store: ScrollbackStore, _ id: TerminalID) -> UInt64 { store.read(id)?.endOffset ?? 0 }

    @Test(.timeLimit(.minutes(1)))
    func thePeriodicFlushPersistsWithoutACleanStop() async throws {
        let f = try await ManagerFixture.make(flushInterval: .milliseconds(50))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
        #expect(await f.terminals.write(Data("echo flushed\n".utf8), to: info.id))
        #expect(await TerminalProbe.eventually { f.terminals.hub.snapshot(info.id).map { String(decoding: $0.data, as: UTF8.self).contains("flushed") } == true })
        let target = try #require(f.terminals.hub.snapshot(info.id)).endOffset
        #expect(await TerminalProbe.eventually { flushedOffset(store, info.id) >= target })
        let persisted = try #require(store.read(info.id))
        #expect(String(decoding: persisted.data, as: UTF8.self).contains("flushed"))
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func closeRemovesTheFileAndALaterFlushDoesNotBringItBack() async throws {
        let f = try await ManagerFixture.make(flushInterval: .milliseconds(50))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
        #expect(await TerminalProbe.eventually { store.read(info.id) != nil })
        try await f.terminals.close(info.id)
        #expect(FileManager.default.fileExists(atPath: store.url(for: info.id).path) == false)
        await f.terminals.flushForTesting()
        #expect(FileManager.default.fileExists(atPath: store.url(for: info.id).path) == false)
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCloseRacingTheRestoreLeavesNothingBehind() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let keep = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let doomed = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        await f.terminals.shutdown()
        let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
        #expect(store.read(doomed.id) != nil)

        let registry = ProcessGroupRegistry()
        let home = f.temp.url.path
        let next = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, shell: f.shell.executable, registry: registry, paths: f.paths
        )
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await next.restoreAll() }
            group.addTask { try? await next.close(doomed.id) }
        }
        let stored = await f.store.session(session.id)
        #expect(stored?.terminals.map(\.id) == [keep.id])
        #expect(registry.live.count == 1)
        #expect(FileManager.default.fileExists(atPath: store.url(for: doomed.id).path) == false)
        #expect(next.hub.snapshot(doomed.id) == nil)
        await next.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionArchivedBeforeTheRestoreIsNotRestored() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        await f.terminals.shutdown()
        try await f.store.updateSession(session.id) { $0.status = .archived }

        let registry = ProcessGroupRegistry()
        let home = f.temp.url.path
        let next = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, shell: f.shell.executable, registry: registry, paths: f.paths
        )
        await next.restoreAll()
        #expect(registry.live.isEmpty)
        await next.shutdown()
    }
}
