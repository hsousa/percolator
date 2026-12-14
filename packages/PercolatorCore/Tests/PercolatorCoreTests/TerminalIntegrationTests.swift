import Darwin
import Foundation
import Synchronization
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// Reads a terminal's client stream sequentially. A wait returns false when the stream ends first; a hang (nothing
/// arriving) is bounded by the test's time limit.
private struct StreamReader {
    var iterator: AsyncStream<TerminalEvent>.Iterator
    var bytes = Data()
    var ended: TerminalNoticeKind?
    private var consumed = 0

    init(_ events: AsyncStream<TerminalEvent>) { iterator = events.makeAsyncIterator() }

    var text: String { String(decoding: bytes, as: UTF8.self) }

    private mutating func pull() async -> Bool {
        switch await iterator.next() {
        case .output(let data)?: bytes.append(data); return true
        case .ended(let kind)?: ended = kind; return true
        case nil: return false
        }
    }

    /// Reads until `text` appears after what earlier waits consumed.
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

    /// The rest of the line after `marker` (read until its line feed; bytes, since `\r\n` is one `Character`), trimmed;
    /// nil when the stream ends first.
    mutating func line(after marker: String) async -> String? {
        guard await until(marker) else { return nil }
        while true {
            if let end = bytes[consumed...].firstIndex(of: 0x0A) {
                let line = String(decoding: bytes[consumed..<end], as: UTF8.self)
                consumed = end + 1
                return line.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if ended != nil { return nil }
            if !(await pull()) { return nil }
        }
    }

    mutating func atLeast(_ count: Int) async -> Bool {
        while bytes.count < count {
            if ended != nil { return false }
            if !(await pull()) { return false }
        }
        return true
    }

    /// Reads to the end of the stream.
    mutating func drain() async { while await pull() {} }
}

private struct Rig {
    let temp: TempDir
    let paths: PercolatorPaths
    let daemon: Daemon
    let registry: ProcessGroupRegistry
    let repo: URL

    static func make(protocolVersion: Int = ProtocolVersion.current) async throws -> Rig {
        let temp = try TempDir()
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let shellDirectory = temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        let shell = try FakeShell(directory: shellDirectory)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = ProcessGroupRegistry()
        let home = temp.url.path
        let path = try StubClaude.path(in: temp.url)
        // Per-session worktrees (#748 pool off): archive tests check the folder is removed.
        try paths.createDirectories()
        try #"{"worktrees": {"reuse": false}}"#.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { CoverageEnvironment.adding(to: ["PATH": path, "HOME": home]) },
            terminalShell: shell.executable, registry: registry, protocolVersion: protocolVersion
        )
        try await daemon.start()
        return Rig(temp: temp, paths: paths, daemon: daemon, registry: registry, repo: repo)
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

    /// The session as a fresh client sees it in its welcome snapshot.
    func stored(_ id: SessionID) async throws -> Session? {
        let (client, welcome) = try await connect()
        await client.close()
        return welcome.snapshot.sessions.first { $0.id == id }
    }

    func teardown() async {
        await daemon.stop()
        temp.remove()
    }
}

/// Whether the process group `group` has no members left.
private func groupIsGone(_ group: pid_t) -> Bool { kill(-group, 0) != 0 && errno == ESRCH }

@Suite(.serialized, .timeLimit(.minutes(1))) struct TerminalIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func openSubscribeInputResizeAndClose() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)

        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        #expect(info.state == .running)
        #expect(try await rig.stored(session.id)?.terminals.map(\.id) == [info.id])

        let (subscription, events) = try await client.subscribe(terminal: info.id)
        #expect(subscription.cols == 80 && subscription.rows == 24)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))
        try await client.sendInput(Data("echo hello\n".utf8), to: info.id)
        #expect(await reader.until("hello"))
        try await client.resizeTerminal(info.id, cols: 100, rows: 40)
        try await client.sendInput(Data("size\n".utf8), to: info.id)
        #expect(await reader.until("40 100"))

        try await client.closeTerminal(info.id)
        await reader.drain()
        #expect(reader.ended == .closed)
        #expect(try await rig.stored(session.id)?.terminals.isEmpty == true)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondClientIsPaintedTheScreenTheFirstSaw() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (first, _) = try await rig.connect()
        let session = try await rig.session(first)
        let info = try await first.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, firstEvents) = try await first.subscribe(terminal: info.id)
        var one = StreamReader(firstEvents)
        #expect(await one.until("READY"))
        try await first.sendInput(Data("echo alpha\necho beta\n".utf8), to: info.id)
        #expect(await one.until("beta\r\n"))

        let (second, _) = try await rig.connect()
        let (subscription, secondEvents) = try await second.subscribe(terminal: info.id)
        // A current client gets the daemon mirror's snapshot (#1386): painted, it shows what the first client's bytes show.
        #expect(subscription.isSnapshot)
        #expect(subscription.replayStart == 0)
        let replayLength = Int(subscription.replayEnd)
        #expect(replayLength > 0)
        var two = StreamReader(secondEvents)
        #expect(await two.atLeast(replayLength))
        let painted = try TerminalMirror(columns: 80, rows: 24, theme: .default)
        painted.feed(Data(two.bytes.prefix(replayLength)), answering: false)
        let direct = try TerminalMirror(columns: 80, rows: 24, theme: .default)
        direct.feed(Data(one.bytes), answering: false)
        #expect(await painted.screen() == direct.screen())
        #expect(await painted.screen().contains("alpha"))

        await first.close(); await second.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func twoClientsSeeLiveOutputAndASlowOneDoesNotAffectTheOther() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (fast, _) = try await rig.connect()
        let (slow, _) = try await rig.connect()
        let session = try await rig.session(fast)
        let info = try await fast.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, fastEvents) = try await fast.subscribe(terminal: info.id)
        // One byte of room and never read until the end: it falls behind as soon as output arrives.
        let (_, slowEvents) = try await slow.subscribe(terminal: info.id, byteCapacity: 1)
        var reader = StreamReader(fastEvents)
        #expect(await reader.until("READY"))

        try await fast.sendInput(Data("spew 3000\necho DONE\n".utf8), to: info.id)
        #expect(await reader.until("DONE"))
        let line = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        let lines = String(decoding: reader.bytes, as: UTF8.self).components(separatedBy: line).count - 1
        #expect(lines == 3000)

        // The slow client's stream ended on its own (it overflowed); the fast one is still live.
        var slowReader = StreamReader(slowEvents)
        await slowReader.drain()
        // It ended by itself (client-side overflow sends no notice) and missed output the fast client got.
        #expect(slowReader.ended == nil)
        #expect(slowReader.bytes.count < reader.bytes.count)
        try await fast.sendInput(Data("echo STILL\n".utf8), to: info.id)
        #expect(await reader.until("STILL"))

        await fast.close(); await slow.close()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func archiveKillsEveryTerminalAndClearsThem(removeWorktree: Bool) async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client, workspace: removeWorktree ? .newWorktree(branch: nil, baseRef: nil) : .root)
        let one = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let two = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, events) = try await client.subscribe(terminal: one.id)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))
        let groups = rig.registry.live
        #expect(groups.count == 2)
        #expect(groups.allSatisfy { kill(-$0, 0) == 0 })

        let response = try await client.request(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: removeWorktree, force: false)))
        guard case let .session(archived) = response else { Issue.record("expected session, got \(response)"); return }
        #expect(archived.status == .archived)
        #expect(archived.terminals.isEmpty)
        for group in groups {
            #expect(await TerminalProbe.eventually { groupIsGone(group) })
        }
        let stored = try await rig.stored(session.id)
        #expect(stored?.status == .archived)
        #expect(stored?.terminals.isEmpty == true)
        if removeWorktree, case let .worktree(path, _, _, _) = session.workspace {
            #expect(FileManager.default.fileExists(atPath: path) == false)
        }
        // The subscriber was told, and the terminals are gone for new requests.
        await reader.drain()
        // With a worktree to remove the shells are killed first (the stream ends `exited`), then the archive removes them.
        #expect(reader.ended == (removeWorktree ? .exited : .closed))
        await #expect(throws: ProtocolError.self) { try await client.closeTerminal(two.id) }
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func daemonStopKillsEveryTerminalGroupAndLeavesThemRunningOnDisk() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        let one = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let two = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, events) = try await client.subscribe(terminal: two.id)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))
        let groups = rig.registry.live
        #expect(groups.count == 2)

        await rig.daemon.stop()
        for group in groups {
            #expect(await TerminalProbe.eventually { groupIsGone(group) })
        }
        await client.close()

        // What the next daemon would load: the exits were not recorded.
        let hub = EventHub()
        let store = StateStore(paths: rig.paths, hub: hub)
        try await store.load()
        let stored = await store.session(session.id)
        #expect(Set(stored?.terminals.map(\.id) ?? []) == [one.id, two.id])
        #expect(stored?.terminals.allSatisfy { $0.state == .running && $0.exitCode == nil && $0.signal == nil } == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func theShutdownWatchdogKillsALiveTerminalGroup() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, events) = try await client.subscribe(terminal: info.id)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))
        let groups = rig.registry.live
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(kill(-group, 0) == 0)

        let (codes, continuation) = AsyncStream.makeStream(of: Int32.self)
        let registry = rig.registry
        let hang = HangingStop()
        defer { hang.release() }
        let coordinator = ShutdownCoordinator(timeout: 0.2, killGroups: { registry.killAll() }, stop: {
            await hang.wait()
        }, exit: { code in continuation.yield(code) })
        coordinator.signalReceived()
        var iterator = codes.makeAsyncIterator()
        #expect(await iterator.next() == 1)
        // killGroups ran before exit, so the group is dying; wait for its members to be reaped.
        #expect(await TerminalProbe.eventually { groupIsGone(group) })

        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedArchiveKillsNothing() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        defer { Task { await client.close() } }
        let session = try await rig.session(client, workspace: .newWorktree(branch: nil, baseRef: nil))
        guard case let .worktree(path, _, _, _) = session.workspace else { Issue.record("expected worktree"); return }
        try "wip\n".write(toFile: path + "/wip.txt", atomically: true, encoding: .utf8)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, events) = try await client.subscribe(terminal: info.id)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))
        let group = try #require(rig.registry.live.first)

        let response = try await client.request(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false)))
        guard case let .failure(error) = response else { Issue.record("expected refusal, got \(response)"); return }
        #expect(error.code == .workspaceDirty)
        #expect(kill(-group, 0) == 0)
        let stored = try await rig.stored(session.id)
        #expect(stored?.status != .archived)
        #expect(stored?.terminals.map(\.id) == [info.id])
        // Still usable.
        try await client.sendInput(Data("echo alive\n".utf8), to: info.id)
        #expect(await reader.until("alive"))
    }

    /// #836: `ifIdle` archives a session whose shells sit at their prompt, without asking.
    @Test(.timeLimit(.minutes(1)))
    func anIfIdleArchiveGoesThroughWithAnIdleShell() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        defer { Task { await client.close() } }
        let session = try await rig.session(client)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, events) = try await client.subscribe(terminal: info.id)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))

        let params = SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false, ifIdle: true)
        guard case let .session(archived) = try await client.request(.sessionArchive(params)) else {
            Issue.record("expected the archive to go through")
            return
        }
        #expect(archived.status == .archived)
    }

    /// #836: a shell running a foreground job refuses an `ifIdle` archive `workRunning` and keeps running; `stopWork`
    /// archive then stops it.
    @Test(.timeLimit(.minutes(1)))
    func anIfIdleArchiveIsRefusedWhileAShellRunsAJob() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        defer { Task { await client.close() } }
        let session = try await rig.session(client)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, events) = try await client.subscribe(terminal: info.id)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))
        let group = try #require(rig.registry.live.first)
        try await client.sendInput(Data("fgjob\n".utf8), to: info.id)
        #expect(await reader.until("FG:"))

        let ifIdle = SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false, ifIdle: true)
        guard case let .failure(error) = try await client.request(.sessionArchive(ifIdle)) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(error.code == .workRunning)
        #expect(kill(-group, 0) == 0)
        #expect(try await rig.stored(session.id)?.status != .archived)

        let stop = SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false, ifIdle: true, stopWork: true)
        guard case let .session(archived) = try await client.request(.sessionArchive(stop)) else {
            Issue.record("expected the archive to go through")
            return
        }
        #expect(archived.status == .archived)
        #expect(await TerminalProbe.eventually { groupIsGone(group) })
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingASessionWithAnExitedTerminalClearsIt() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        defer { Task { await client.close() } }
        let session = try await rig.session(client)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, events) = try await client.subscribe(terminal: info.id)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))
        try await client.sendInput(Data("exit 0\n".utf8), to: info.id)
        await reader.drain()
        #expect(reader.ended == .exited)
        // recordExit persists before it finishes the stream, so the exit is already stored.
        #expect(try await rig.stored(session.id)?.terminals.first?.state == .exited)

        let response = try await client.request(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false)))
        guard case let .session(archived) = response else { Issue.record("expected session, got \(response)"); return }
        #expect(archived.status == .archived)
        #expect(archived.terminals.isEmpty)
    }

    /// Reads `events` until the session's first terminal reports `expected` as its program; false if the stream ends.
    private func until(_ expected: [String]?, in events: inout AsyncStream<SequencedEvent>.Iterator, session: SessionID) async -> Bool {
        while let event = await events.next() {
            if case let .sessionUpserted(upserted) = event.event, upserted.id == session, let terminal = upserted.terminals.first,
               terminal.program == expected {
                return true
            }
        }
        return false
    }

    @Test(.timeLimit(.minutes(1)))
    /// The real lookup (#1392): a foreground job is the terminal's program (macOS's perl runs as `perl5.x`), until the
    /// terminal exits.
    func aForegroundJobIsTheProgramUntilTheTerminalExits() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        defer { Task { await client.close() } }
        var published = client.events.makeAsyncIterator()
        let session = try await rig.session(client)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, events) = try await client.subscribe(terminal: info.id)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))
        // The shell leads its own group (and session).
        let shell = try #require(rig.registry.live.first)
        try await client.sendInput(Data("fgjob\n".utf8), to: info.id)
        let job = try #require(await reader.line(after: "FG:").flatMap { pid_t($0) })
        defer { kill(job, SIGKILL) }
        #expect(await until(["perl"], in: &published, session: session.id))

        // The shell dies under its job: the exit clears the program.
        kill(shell, SIGKILL)
        kill(job, SIGKILL)
        await reader.drain()
        #expect(reader.ended == .exited)
        let stored = try #require(try await rig.stored(session.id)?.terminals.first)
        #expect(stored.state == .exited)
        #expect(stored.program == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aClientSpeakingProtocolVersionOneGetsVersionMismatch() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let response = try await rawHello(protocolVersion: 1, at: rig.paths.socket)
        guard case let .failure(failure) = response else { Issue.record("expected versionMismatch, got \(response)"); return }
        #expect(failure.code == .versionMismatch)
        #expect(failure.mismatch?.runningTerminals == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func aVersionMismatchCountsTheRunningTerminals() async throws {
        let rig = try await Rig.make()
        defer { await rig.teardown() }
        let (client, _) = try await rig.connect()
        let session = try await rig.session(client)
        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, events) = try await client.subscribe(terminal: info.id)
        var reader = StreamReader(events)
        #expect(await reader.until("READY"))

        let response = try await rawHello(protocolVersion: 1, at: rig.paths.socket)
        await client.close()
        guard case let .failure(failure) = response else { Issue.record("expected versionMismatch, got \(response)"); return }
        #expect(failure.mismatch == VersionMismatch(daemonVersion: "test", protocolVersion: ProtocolVersion.current, runningTerminals: 1, busyAgents: 0, backgroundTasks: 0, minimumPeer: ProtocolVersion.minimumPeer))
    }

    @Test(.timeLimit(.minutes(1)))
    func aDaemonWithAnotherProtocolVersionSpeaksOnlyThatVersion() async throws {
        let next = ProtocolVersion.current + 1
        let rig = try await Rig.make(protocolVersion: next)
        defer { await rig.teardown() }
        let refused = try await rawHello(protocolVersion: ProtocolVersion.current, at: rig.paths.socket)
        guard case let .failure(failure) = refused else { Issue.record("expected versionMismatch, got \(refused)"); return }
        #expect(failure.mismatch?.protocolVersion == next)
        let welcomed = try await rawHello(protocolVersion: next, at: rig.paths.socket)
        guard case let .welcome(welcome) = welcomed else { Issue.record("expected welcome, got \(welcomed)"); return }
        #expect(welcome.protocolVersion == next)
    }

    /// The answer to one hello at `protocolVersion` on a fresh connection, below `DaemonClient` (which would refuse to send it).
    private func rawHello(protocolVersion: Int, at socket: URL) async throws -> Response {
        let connection = try await SocketTransport.connect(unixPath: socket.path)
        defer { connection.cancel() }
        try await connection.send(Envelope.request(id: 1, .hello(Hello(protocolVersion: protocolVersion, clientKind: .test))).frame())
        var iterator = connection.frames.makeAsyncIterator()
        while let frame = try await iterator.next() {
            if case let .response(1, response)? = try? Envelope(frame: frame) { return response }
        }
        throw CancellationError()
    }
}
