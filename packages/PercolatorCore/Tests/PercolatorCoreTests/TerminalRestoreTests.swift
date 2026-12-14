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
        let path = try StubClaude.path(in: temp.url)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": path, "HOME": home] },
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
        guard case let .sessionCreated(sessionCreated) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "work", workspace: workspace))), case let session = sessionCreated.session else {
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

private extension ScrollbackStore {
    func exists(_ id: TerminalID) -> Bool { url(for: id).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
}

private func groupIsGone(_ group: pid_t) -> Bool { kill(-group, 0) != 0 && errno == ESRCH }

private func replay(_ client: DaemonClient, _ id: TerminalID) async throws -> (TerminalSubscription, StreamReader) {
    let (subscription, events) = try await client.subscribe(terminal: id)
    return (subscription, StreamReader(events))
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalRestoreTests {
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
        // The client got the mirror's snapshot (stream-local offsets) then live bytes: the ring holds at least the live ones.
        #expect(subscription.isSnapshot)
        let firstRunEnd = UInt64(reader.bytes.count) - subscription.replayEnd
        let firstStart: UInt64 = 0
        await client.close()
        await first.daemon.stop()
        let persisted = try #require(rig.scrollback(session).read(info.id))
        #expect(persisted.endOffset >= firstRunEnd)

        let second = try await rig.start()
        defer { Task { await second.daemon.stop() } }
        let (client2, welcome) = try await rig.connect()
        defer { Task { await client2.close() } }
        let restored = try #require(welcome.snapshot.sessions.first { $0.id == session.id }?.terminals.first)
        #expect(restored.id == info.id)
        #expect(restored.state == .running)
        #expect(second.registry.live.count == 1)

        // An older client's byte replay, exact stream arithmetic: the seed occupies replayStart ..< persisted.endOffset (no
        // double count), then the marker, then whatever the new shell has printed so far.
        let old = try await RawClient.connect(rig.paths.socket, protocolVersion: ProtocolVersion.terminalSnapshot - 1)
        defer { old.close() }
        let byteReplay = try await old.subscribe(info.id, stream: 9)
        #expect(byteReplay.snapshot == nil)
        #expect(byteReplay.replayEnd >= firstRunEnd)
        let marker = Data(TerminalSupervisor.restoredMarker.utf8)
        // It starts by turning off whatever modes the old program left on (the replay would otherwise keep them).
        #expect(marker.starts(with: Data(TerminalModeReset.sequence.utf8)))
        #expect(byteReplay.replayStart == firstStart)
        #expect(byteReplay.replayStart == persisted.endOffset - UInt64(persisted.data.count))
        #expect(byteReplay.replayEnd >= persisted.endOffset + UInt64(marker.count))
        let replayed = Data(await old.collect(stream: 9, until: "terminal restored]").frames.reduce(Data()) { $0 + $1.bytes })
        #expect(replayed.prefix(persisted.data.count) == persisted.data)
        #expect(replayed.dropFirst(persisted.data.count).starts(with: marker.prefix(marker.count - 2)))

        // A current client is painted from the restored mirror: the old output, the marker's text, the new shell.
        var (resubscription, again) = try await replay(client2, info.id)
        #expect(resubscription.isSnapshot)
        #expect(resubscription.replayStart == 0)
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
        var (firstSubscription, reader) = try await replay(client, info.id)
        #expect(await reader.until("RUN:make all"))
        #expect(await reader.until("READY"))
        await client.close()
        await first.daemon.stop()
        let persisted = try #require(rig.scrollback(session).read(info.id))
        #expect(persisted.endOffset >= UInt64(reader.bytes.count) - firstSubscription.replayEnd)

        let second = try await rig.start()
        defer { Task { await second.daemon.stop() } }
        let (client2, _) = try await rig.connect()
        defer { Task { await client2.close() } }
        let old = try await RawClient.connect(rig.paths.socket, protocolVersion: ProtocolVersion.terminalSnapshot - 1)
        defer { old.close() }
        let byteReplay = try await old.subscribe(info.id, stream: 9)
        #expect(byteReplay.replayEnd >= persisted.endOffset + UInt64(TerminalSupervisor.restoredMarker.utf8.count))
        var (_, again) = try await replay(client2, info.id)
        #expect(await again.until("RUN:make all"))
        #expect(await again.until("terminal restored]"))
        // The command ran once more, after the marker.
        #expect(await again.until("RUN:make all"))
        #expect(second.registry.live.count == 1)
    }

    /// Records an older daemon left (#997): a terminal that ran an agent's TUI keeps its command for display only. A
    /// restore starts no shell under its name, a restart runs a plain one, and the agent's retired `mode` is ignored.
    @Test(.timeLimit(.minutes(1)))
    func aStoredCommandWithoutAPresetIsNeverRunAgain() async throws {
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

        let text = try #require(try StateRows.sessionJSON(rig.paths, session.id))
        var stored = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        var terminals = try #require(stored["terminals"] as? [[String: Any]])
        var agents = try #require(stored["agents"] as? [[String: Any]])
        terminals[0]["command"] = "claude --resume old"
        terminals[0]["agentID"] = session.agents[0].id.description
        agents[0]["mode"] = "terminal"
        stored["terminals"] = terminals
        stored["agents"] = agents
        let json = try #require(String(data: try JSONSerialization.data(withJSONObject: stored), encoding: .utf8))
        try StateRows.seedRaw(
            rig.paths, session: (id: session.id.description, projectID: session.projectID.description, json: json)
        )

        let second = try await rig.start()
        defer { Task { await second.daemon.stop() } }
        let (client2, welcome) = try await rig.connect()
        defer { Task { await client2.close() } }
        let restored = try #require(welcome.snapshot.sessions.first { $0.id == session.id })
        #expect(restored.agents.map(\.id) == session.agents.map(\.id))
        #expect(restored.terminals.map(\.state) == [.exited])
        #expect(restored.terminals.map(\.exitCode) == [127])
        #expect(second.registry.live.isEmpty)
        var (_, again) = try await replay(client2, info.id)
        await again.drain()
        #expect(again.text.contains("terminal not restored: its command is never run again"))
        #expect(!again.text.contains("RUN:"))

        guard case let .terminal(back) = try await client2.request(.terminalRestart(TerminalRestartParams(terminalID: info.id, cols: 80, rows: 24))) else {
            Issue.record("no restart"); return
        }
        #expect(back.command == nil)
        var (_, restarted) = try await replay(client2, info.id)
        // Only the new shell answers this, after whatever it printed on start.
        try await client2.sendInput(Data("printf new-shell-\\141nswered\n".utf8), to: info.id)
        #expect(await restarted.until("new-shell-answered"))
        #expect(!restarted.text.contains("RUN:"))
    }

    /// A program left in the stored session (a crash before it cleared) never comes back: the restored shell runs none
    /// yet, and an exited terminal runs nothing (#1392).
    @Test(.timeLimit(.minutes(1)))
    func aStoredProgramIsClearedOnRestore() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let first = try await rig.start()
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        let running = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        var (_, reader) = try await replay(client, running.id)
        #expect(await reader.until("READY"))
        let exited = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        var (_, ending) = try await replay(client, exited.id)
        #expect(await ending.until("READY"))
        try await client.sendInput(Data("exit 0\n".utf8), to: exited.id)
        await ending.drain()
        await client.close()
        await first.daemon.stop()

        try StateRows.editSession(rig.paths, session.id) { stored in
            var terminals = stored["terminals"] as? [[String: Any]] ?? []
            for index in terminals.indices { terminals[index]["program"] = ["nvim"] }
            stored["terminals"] = terminals
        }
        #expect(try StateRows.sessions(rig.paths).first { $0.id == session.id }?.terminals.compactMap(\.program) == [["nvim"], ["nvim"]])

        let second = try await rig.start()
        let (client2, welcome) = try await rig.connect()
        let restored = try #require(welcome.snapshot.sessions.first { $0.id == session.id })
        #expect(restored.terminals.map(\.state) == [.running, .exited])
        #expect(restored.terminals.map(\.program) == [nil, nil])
        await client2.close()
        await second.daemon.stop()
        #expect(try StateRows.sessions(rig.paths).first { $0.id == session.id }?.terminals.allSatisfy { $0.program == nil } == true)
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
        #expect(again.text.contains("terminal restored]") == false)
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

        // What a crash leaves: the ledger lists a live shell group, and the stored session still says `running`.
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
        #expect(store.exists(one.id) == false)
        #expect(store.exists(two.id))
        let response = try await client2.request(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false)))
        guard case .session = response else { Issue.record("expected session, got \(response)"); return }
        #expect(store.exists(two.id) == false)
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

    /// One flush tick on `clock`: advances past it and returns once the tick (its file write included) is done and the
    /// loop sleeps again.
    private func tick(_ clock: ManualClock, _ interval: Duration) async {
        await clock.waitForSleepers(1)
        clock.advance(by: interval)
        await clock.waitForSleepers(1)
    }

    /// Ticks on a manual clock (#588: real 20 ms appends against a 50 ms tick flaked once a loaded run stretched a sleep).
    @Test(.timeLimit(.minutes(1)))
    func aTerminalThatKeepsPrintingIsNotRewrittenEveryTickButOnceItGoesQuiet() async throws {
        let clock = ManualClock()
        let interval: Duration = .seconds(5)
        let f = try await ManagerFixture.make(flushInterval: interval, flushMaxStaleness: .seconds(3600), flushClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
        await f.terminals.flushForTesting()
        let before = try #require(store.read(info.id)).endOffset
        for _ in 0 ..< 5 {
            f.terminals.hub.append(Data("tick\n".utf8), to: info.id)
            await tick(clock, interval)
            #expect(store.read(info.id)?.endOffset == before)
        }
        // Quiet now; the shell may still print once (its prompt), which only delays the write by a tick.
        var ticks = 0
        while flushedOffset(store, info.id) < (f.terminals.hub.snapshot(info.id)?.endOffset ?? .max), ticks < 3 {
            await tick(clock, interval)
            ticks += 1
        }
        let target = try #require(f.terminals.hub.snapshot(info.id)).endOffset
        #expect(target > before)
        #expect(flushedOffset(store, info.id) == target)
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aTerminalThatNeverGoesQuietIsStillWrittenAfterTheStalenessBound() async throws {
        let clock = ManualClock()
        let interval: Duration = .seconds(5)
        let f = try await ManagerFixture.make(flushInterval: interval, flushMaxStaleness: .seconds(15), flushClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
        await f.terminals.flushForTesting()
        let before = try #require(store.read(info.id)).endOffset
        // Dirty from the first tick on: ticks 2 and 3 are 5 s and 10 s in, short of the bound; tick 4 reaches 15 s.
        for _ in 0 ..< 3 {
            f.terminals.hub.append(Data("tick\n".utf8), to: info.id)
            await tick(clock, interval)
            #expect(flushedOffset(store, info.id) == before)
        }
        f.terminals.hub.append(Data("tick\n".utf8), to: info.id)
        await tick(clock, interval)
        #expect(flushedOffset(store, info.id) > before)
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
        #expect(store.exists(info.id) == false)
        await f.terminals.flushForTesting()
        #expect(store.exists(info.id) == false)
        await f.terminals.shutdown()
    }

    /// Two terminals persisted by a first supervisor that was shut down (sessions still say `running`), and a second supervisor over the same store.
    private struct RestoreRig {
        let f: ManagerFixture
        let session: Session
        let keep: TerminalInfo
        let doomed: TerminalInfo
        let store: ScrollbackStore
        let registry: ProcessGroupRegistry
        let next: TerminalSupervisor

        static func make() async throws -> RestoreRig {
            let f = try await ManagerFixture.make()
            let session = try await f.rootSession()
            let params = TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24)
            let keep = try await f.manager.openTerminal(params)
            let doomed = try await f.manager.openTerminal(params)
            await f.terminals.shutdown()
            let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
            let registry = ProcessGroupRegistry()
            let home = f.temp.url.path
            let next = TerminalSupervisor(
                store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
                environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, shell: f.shell.executable, registry: registry, paths: f.paths
            )
            return RestoreRig(f: f, session: session, keep: keep, doomed: doomed, store: store, next: next, registry: registry)
        }

        private init(f: ManagerFixture, session: Session, keep: TerminalInfo, doomed: TerminalInfo, store: ScrollbackStore, next: TerminalSupervisor, registry: ProcessGroupRegistry) {
            self.f = f; self.session = session; self.keep = keep; self.doomed = doomed; self.store = store; self.next = next; self.registry = registry
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aCloseIssuedWhileTheRestoreIsSuspendedLeavesNothingBehind() async throws {
        let rig = try await RestoreRig.make()
        defer { rig.f.temp.remove() }
        #expect(rig.store.exists(rig.doomed.id))
        let next = rig.next, doomed = rig.doomed.id
        await next.setAfterRestoreQueuedForTesting { try? await next.close(doomed) }
        await next.restoreAll()
        let stored = await rig.f.store.session(rig.session.id)
        #expect(stored?.terminals.map(\.id) == [rig.keep.id])
        #expect(rig.next.hub.snapshot(doomed) == nil)
        #expect(!rig.store.exists(doomed))
        #expect(rig.store.exists(rig.keep.id))
        // Only the kept terminal got a shell.
        #expect(rig.registry.live.count == 1)
        await next.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func anArchiveIssuedWhileTheRestoreIsSuspendedSpawnsNothingAndLeavesNoFiles() async throws {
        let rig = try await RestoreRig.make()
        defer { rig.f.temp.remove() }
        let next = rig.next, f = rig.f, sessionID = rig.session.id
        let ids = [rig.keep.id, rig.doomed.id]
        await next.setAfterRestoreQueuedForTesting {
            _ = try? await f.store.updateSession(sessionID) { $0.status = .archived }
            await next.stop(ids)
        }
        await next.restoreAll()
        #expect(rig.registry.live.isEmpty)
        #expect(ids.allSatisfy { !rig.store.exists($0) })
        #expect(ids.allSatisfy { next.hub.snapshot($0) == nil })
        await next.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFlushRunningWhileATerminalIsClosingWritesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let store = ScrollbackStore(directory: f.paths.projectDirectory(session.projectID).appending(path: "terminals", directoryHint: .isDirectory))
        #expect(await TerminalProbe.eventually { f.terminals.hub.snapshot(info.id)?.endOffset ?? 0 > 0 })
        await f.terminals.flushForTesting()
        let before = try #require(store.read(info.id)).endOffset
        #expect(await f.terminals.write(Data("echo more\n".utf8), to: info.id))
        #expect(await TerminalProbe.eventually { (f.terminals.hub.snapshot(info.id)?.endOffset ?? 0) > before })
        let terminals = f.terminals
        await terminals.setAfterClosingForTesting {
            // The entry is closing and the stream moved: a flush now must not write.
            await terminals.flushForTesting()
            #expect(store.read(info.id)?.endOffset == before)
        }
        try await terminals.close(info.id)
        #expect(!store.exists(info.id))
        await terminals.shutdown()
    }

    /// Opens a terminal on a daemon over `rig` and stops it, leaving a running terminal on disk for the next start to restore.
    private func leaveARunningTerminal(_ rig: Rig) async throws {
        let first = try await rig.start()
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        _ = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        await client.close()
        await first.daemon.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSocketPathThatIsTooLongFailsBeforeAnyTerminalIsRestored() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try await leaveARunningTerminal(rig)

        // The same home through a long symlinked path, so its socket path no longer fits sockaddr_un.
        let long = rig.temp.url.appending(path: String(repeating: "d", count: 90))
        try FileManager.default.createSymbolicLink(at: long, withDestinationURL: rig.paths.root)
        let paths = PercolatorPaths(root: long)
        let registry = ProcessGroupRegistry()
        let limit = PercolatorHome.maxSocketPathBytes
        let bytes = paths.socket.path.utf8.count
        #expect(bytes > limit)
        await #expect(throws: DaemonError.socketPathTooLong(path: paths.socket.path, bytes: bytes, limit: limit)) {
            let daemon = try await Daemon(paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin"] }, terminalShell: rig.shell.executable, registry: registry)
            try await daemon.start()
        }
        #expect(registry.live.isEmpty, "no shell was spawned")
        #expect(DaemonError.socketPathTooLong(path: "/x", bytes: 200, limit: 103).localizedDescription.contains("PERCOLATOR_HOME"))
        // The home is untouched: a daemon over the short path still starts (so the lock wasn't taken either).
        let ok = try await rig.start()
        await ok.daemon.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aServerThatFailsToStartLeavesNoShellAndReleasesTheLock() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try await leaveARunningTerminal(rig)

        // An immutable file where the socket goes: it can't be replaced, so the bind fails after terminals were restored.
        try Data().write(to: rig.paths.socket)
        #expect(chflags(rig.paths.socket.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(rig.paths.socket.path, 0) }

        let registry = ProcessGroupRegistry()
        let home = rig.temp.url.path
        let daemon = try await Daemon(
            paths: rig.paths, version: "test", environment: { ["PATH": "/usr/bin:/bin", "HOME": home] },
            terminalShell: rig.shell.executable, registry: registry
        )
        var failed = false
        do { try await daemon.start() } catch { failed = true }
        #expect(failed)
        #expect(registry.live.isEmpty, "the restored shell was stopped")

        // The lock is free again: a second daemon over the same home starts.
        _ = chflags(rig.paths.socket.path, 0)
        let again = try await rig.start()
        await again.daemon.stop()
    }
}
