import Darwin
import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Feeds an attachment (replay, then live bytes) into a `TerminalProbe` and remembers how the stream ended.
private final class EndBox: Sendable {
    let kind = Mutex<TerminalNoticeKind?>(nil)
}

private final class Watch: Sendable {
    let probe = TerminalProbe()
    private let ended = EndBox()
    private let task: Mutex<Task<Void, Never>?> = Mutex(nil)

    init(_ attachment: TerminalAttachment) {
        probe.sink(attachment.replay)
        let probe = probe
        let subscriber = attachment.subscriber
        let ended = ended
        let task = Task {
            await subscriber.drain { delivery in
                switch delivery {
                case let .bytes(_, data): probe.sink(data)
                case let .ended(kind): ended.kind.withLock { $0 = kind }
                }
            }
            probe.finish()
        }
        self.task.withLock { $0 = task }
    }

    /// Waits for the stream to end; nil if it was cancelled without an end.
    func end() async -> TerminalNoticeKind? {
        await task.withLock { $0 }?.value
        return ended.kind.withLock { $0 }
    }
}

private func writeConfig(_ f: ManagerFixture, _ json: String) throws {
    try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
}

private func openParams(_ session: Session, preset: String? = nil) -> TerminalOpenParams {
    TerminalOpenParams(sessionID: session.id, preset: preset, cols: 100, rows: 30)
}

private func send(_ f: ManagerFixture, _ id: TerminalID, _ command: String) async {
    #expect(await f.terminals.write(Data((command + "\n").utf8), to: id))
}

private func groupIsGone(_ pgid: pid_t) -> Bool {
    kill(-pgid, 0) != 0 && errno == ESRCH
}

private func expectProtocolError(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> some Any) async {
    do {
        _ = try await body()
        Issue.record("expected \(code)", sourceLocation: sourceLocation)
    } catch let error as ProtocolError {
        #expect(error.code == code, sourceLocation: sourceLocation)
    } catch {
        Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
    }
}

@Suite struct TerminalSupervisorTests {
    @Test(.timeLimit(.minutes(1)))
    func openReturnsARunningTerminalStoredOnTheSessionAndPublishedBeforeItStarts() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        var events = f.hub.subscribe().makeAsyncIterator()

        let info = try await f.manager.openTerminal(openParams(session))
        #expect(info.state == .running)
        #expect(info.name == "shell")
        #expect(info.command == nil)
        #expect(info.cwd == f.repo.path)
        #expect(info.createdAt == ManagerFixture.now)
        #expect(await f.store.session(session.id)?.terminals == [info])
        #expect(await f.store.session(containingTerminal: info.id)?.id == session.id)

        let event = try #require(await events.next())
        guard case let .sessionUpserted(published) = event.event else { Issue.record("expected session.upserted"); return }
        #expect(published.terminals == [info])

        // The shell really started in the workspace.
        let watch = Watch(try await f.terminals.attach(info.id))
        await watch.probe.waitFor("READY")
        await send(f, info.id, "env PWD")
        await watch.probe.waitFor(f.repo.path)
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPresetWithACommandRunsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f, #"{"terminals": [{"name": "zsh"}, {"name": "build", "command": "make all"}]}"#)
        let session = try await f.rootSession()

        let info = try await f.manager.openTerminal(openParams(session, preset: "build"))
        #expect(info.name == "build")
        #expect(info.command == "make all")
        await Watch(try await f.terminals.attach(info.id)).probe.waitFor("RUN:make all")
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownPresetOrBadSizeIsRejectedAndNothingIsPersisted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        await expectProtocolError(.invalidRequest) { try await f.manager.openTerminal(openParams(session, preset: "nope")) }
        await expectProtocolError(.invalidRequest) {
            try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 0, rows: 30))
        }
        await expectProtocolError(.invalidRequest) {
            try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 0))
        }
        #expect(await f.store.session(session.id)?.terminals == [])
        #expect(f.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSeventeenthTerminalIsRejected() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let existing = (0 ..< TerminalLaunch.maxTerminalsPerSession).map {
            TerminalInfo(id: TerminalID(host: ManagerFixture.host), name: "t\($0)", command: nil, cwd: f.repo.path, createdAt: ManagerFixture.now)
        }
        try await f.store.updateSession(session.id) { $0.terminals = existing }
        await expectProtocolError(.invalidRequest) { try await f.manager.openTerminal(openParams(session)) }
        #expect(await f.store.session(session.id)?.terminals == existing)
        #expect(f.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingWorkspaceFailsToLaunchAndPersistsNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) {
            $0.workspace = .worktree(path: f.temp.url.appending(path: "gone").path, branch: nil, baseRef: nil, owned: false)
        }
        await expectProtocolError(.launchFailed) { try await f.manager.openTerminal(openParams(session)) }
        #expect(await f.store.session(session.id)?.terminals == [])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSpawnFailureRemovesTheTerminalFromTheSessionAndTheHub() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let broken = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { [:] }, shell: f.temp.url.appending(path: "no-such-shell"), registry: f.registry
        )
        let project = try #require(await f.store.project(session.projectID))
        var events = f.hub.subscribe().makeAsyncIterator()

        await expectProtocolError(.launchFailed) { try await broken.open(openParams(session), session: session, project: project) }
        #expect(await f.store.session(session.id)?.terminals == [])
        // The terminal was persisted first (that's where its id is visible), then taken out again.
        let first = try #require(await events.next())
        guard case let .sessionUpserted(persisted) = first.event, let id = persisted.terminals.first?.id else {
            Issue.record("expected the terminal to be persisted before the spawn"); return
        }
        let second = try #require(await events.next())
        guard case let .sessionUpserted(removed) = second.event else { Issue.record("expected session.upserted"); return }
        #expect(removed.terminals.isEmpty)
        #expect(broken.hub.snapshot(id) == nil)
        #expect(broken.hub.subscribe(id) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func anArchivedSessionCantOpenTerminals() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        await expectProtocolError(.invalidRequest) { try await f.manager.openTerminal(openParams(session)) }
        #expect(await f.store.session(session.id)?.terminals == [])
    }

    @Test(.timeLimit(.minutes(1)))
    func outputReachesSubscribersAndALaterAttachReplaysIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(openParams(session))

        let live = Watch(try await f.terminals.attach(info.id))
        await live.probe.waitFor("READY")
        await send(f, info.id, "echo hello-terminal")
        await live.probe.waitFor("hello-terminal")

        let late = try await f.terminals.attach(info.id)
        #expect(late.info.id == info.id)
        #expect(late.cols == 100 && late.rows == 30)
        #expect(late.replayStart == 0)
        #expect(String(decoding: late.replay, as: UTF8.self).contains("hello-terminal"))
        late.detach()
        late.detach()
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aNaturalExitIsRecordedAndEndsSubscribers() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(openParams(session))
        let watch = Watch(try await f.terminals.attach(info.id))
        await watch.probe.waitFor("READY")

        await send(f, info.id, "exit 3")
        #expect(await watch.end() == .exited)
        let stored = try #require(await f.store.session(session.id)?.terminals.first)
        #expect(stored.state == .exited)
        #expect(stored.exitCode == 3)
        #expect(stored.signal == nil)

        // The scrollback survives the exit.
        let later = try await f.terminals.attach(info.id)
        #expect(later.info.state == .exited)
        let replay = Watch(later)
        await replay.probe.waitFor("READY")
        #expect(await replay.end() == .exited)
        #expect(await f.terminals.write(Data("echo x\n".utf8), to: info.id) == false)
        await #expect(throws: ProtocolError.self) { try await f.terminals.resize(info.id, cols: 80, rows: 24) }
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func closeKillsTheGroupRemovesTheTerminalAndRecordsNoExit() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(openParams(session))
        let watch = Watch(try await f.terminals.attach(info.id))
        await watch.probe.waitFor("READY")
        let groups = f.registry.live
        #expect(groups.count == 1)
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.terminals.close(info.id)
        #expect(await watch.end() == .closed)
        #expect(await f.store.session(session.id)?.terminals == [])
        for group in groups { #expect(groupIsGone(group)) }
        #expect(f.registry.live.isEmpty)
        let hub = f.terminals.hub; #expect(hub.snapshot(info.id) == nil)

        // Everything published since the close began, up to a sentinel: one removal, no exit.
        try await f.store.updateSession(session.id) { $0.name = "sentinel" }
        var sawTerminals: [[TerminalInfo]] = []
        while let event = await events.next() {
            guard case let .sessionUpserted(published) = event.event, published.id == session.id else { continue }
            if published.name == "sentinel" { break }
            sawTerminals.append(published.terminals)
        }
        #expect(sawTerminals == [[]])

        await expectProtocolError(.notFound) { try await f.terminals.close(info.id) }
        await expectProtocolError(.notFound) { try await f.terminals.attach(info.id) }
    }

    @Test(.timeLimit(.minutes(1)))
    func closingAStoredTerminalWithNoLiveProcessRemovesItFromTheSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // As after a daemon restart: the session says running, but this run never opened it.
        let stale = TerminalInfo(id: TerminalID(host: ManagerFixture.host), name: "shell", command: nil, cwd: f.repo.path, createdAt: ManagerFixture.now)
        try await f.store.updateSession(session.id) { $0.terminals = [stale] }
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.terminals.close(stale.id)
        #expect(await f.store.session(session.id)?.terminals == [])
        let event = try #require(await events.next())
        guard case let .sessionUpserted(published) = event.event else { Issue.record("expected session.upserted"); return }
        #expect(published.id == session.id && published.terminals.isEmpty)
        await expectProtocolError(.notFound) { try await f.terminals.close(stale.id) }
    }

    @Test(.timeLimit(.minutes(1)))
    func theStoreRecheckRejectsACallerCopyThatIsStale() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        let stale = session // the caller read it with no terminals and room to spare

        // The store has meanwhile filled up.
        let existing = (0 ..< TerminalLaunch.maxTerminalsPerSession).map {
            TerminalInfo(id: TerminalID(host: ManagerFixture.host), name: "t\($0)", command: nil, cwd: f.repo.path, createdAt: ManagerFixture.now)
        }
        try await f.store.updateSession(session.id) { $0.terminals = existing }
        await expectProtocolError(.invalidRequest) { try await f.terminals.open(openParams(session), session: stale, project: project) }
        #expect(await f.store.session(session.id)?.terminals == existing)

        // And then it was archived.
        try await f.store.updateSession(session.id) { $0.terminals = []; $0.status = .archived }
        await expectProtocolError(.invalidRequest) { try await f.terminals.open(openParams(session), session: stale, project: project) }
        #expect(await f.store.session(session.id)?.terminals == [])
        #expect(f.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionThatVanishedFromTheStoreIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        var ghost = session
        ghost.id = SessionID(host: ManagerFixture.host)
        await expectProtocolError(.notFound) { try await f.terminals.open(openParams(ghost), session: ghost, project: project) }
    }

    @Test(.timeLimit(.minutes(1)))
    func resizeReachesTheChild() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(openParams(session))
        let watch = Watch(try await f.terminals.attach(info.id))
        await watch.probe.waitFor("READY")

        try await f.terminals.resize(info.id, cols: 120, rows: 40)
        await send(f, info.id, "size")
        await watch.probe.waitFor("40 120")
        #expect(try await f.terminals.attach(info.id).cols == 120)
        await expectProtocolError(.invalidRequest) { try await f.terminals.resize(info.id, cols: 0, rows: 40) }
        await expectProtocolError(.notFound) { try await f.terminals.resize(TerminalID(host: ManagerFixture.host), cols: 80, rows: 24) }
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func resizingAnExitedTerminalIsRejected() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(openParams(session))
        let watch = Watch(try await f.terminals.attach(info.id))
        await watch.probe.waitFor("READY")
        await send(f, info.id, "exit 0")
        #expect(await watch.end() == .exited)
        await expectProtocolError(.invalidRequest) { try await f.terminals.resize(info.id, cols: 80, rows: 24) }
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopRemovesSeveralTerminals() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let first = try await f.manager.openTerminal(openParams(session))
        let second = try await f.manager.openTerminal(openParams(session))
        let watches = [Watch(try await f.terminals.attach(first.id)), Watch(try await f.terminals.attach(second.id))]
        for watch in watches { await watch.probe.waitFor("READY") }
        #expect(f.registry.live.count == 2)

        await f.terminals.stop([first.id, second.id])
        for watch in watches { #expect(await watch.end() == .closed) }
        #expect(await f.store.session(session.id)?.terminals == [])
        #expect(f.registry.live.isEmpty)
        let hub = f.terminals.hub; #expect(hub.snapshot(first.id) == nil)
        await expectProtocolError(.notFound) { try await f.terminals.close(second.id) }
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownKillsEveryGroupAndRecordsNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let first = try await f.manager.openTerminal(openParams(session))
        let second = try await f.manager.openTerminal(openParams(session))
        for id in [first.id, second.id] { await Watch(try await f.terminals.attach(id)).probe.waitFor("READY") }
        let groups = f.registry.live
        #expect(groups.count == 2)

        await f.terminals.shutdown()
        for group in groups { #expect(groupIsGone(group)) }
        #expect(f.registry.live.isEmpty)
        await expectProtocolError(.internalError) { try await f.manager.openTerminal(openParams(session)) }

        // What is on disk still says running: the next start sees them as it would after a crash.
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        let stored = try #require(await reloaded.session(session.id)).terminals
        #expect(stored.map(\.id) == [first.id, second.id])
        #expect(stored.allSatisfy { $0.state == .running && $0.exitCode == nil && $0.signal == nil })
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownDuringTheOpenAfterItIsPersistedSpawnsNothingAndUnpersists() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        let registry = ProcessGroupRegistry()
        let supervisor = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin"] }, shell: f.shell.executable, registry: registry
        )
        // Shutdown lands exactly in the window between persisting the terminal and spawning it.
        await supervisor.setAfterPersistForTesting { await supervisor.shutdown() }
        await expectProtocolError(.internalError) { try await supervisor.open(openParams(session), session: session, project: project) }
        #expect(registry.live.isEmpty)
        #expect(await f.store.session(session.id)?.terminals == [])
    }

    @Test(.timeLimit(.minutes(3)))
    func openRacingShutdownNeverLeavesALiveProcess() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        for _ in 0 ..< 50 {
            let registry = ProcessGroupRegistry()
            let supervisor = TerminalSupervisor(
                store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
                environment: { ["PATH": "/usr/bin:/bin"] }, shell: f.shell.executable, registry: registry
            )
            try await f.store.updateSession(session.id) { $0.terminals = [] }
            async let opened: Result<TerminalInfo, any Error> = {
                do { return .success(try await supervisor.open(openParams(session), session: session, project: project)) } catch { return .failure(error) }
            }()
            async let stopped: Void = supervisor.shutdown()
            let result = await opened
            await stopped
            // A late `open` is refused; one that got in was stopped. Either way nothing lives on.
            await supervisor.shutdown()
            #expect(registry.live.isEmpty)
            let stored = try #require(await f.store.session(session.id)).terminals
            switch result {
            case let .success(info): #expect(stored == [info])
            case let .failure(error): #expect((error as? ProtocolError)?.code == .internalError); #expect(stored.isEmpty)
            }
        }
    }

    @Test(.timeLimit(.minutes(3)))
    func closeRacingANaturalExitChangesStateOnceAndNeverResurrectsTheTerminal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        for _ in 0 ..< 25 {
            let info = try await f.manager.openTerminal(openParams(session))
            let watch = Watch(try await f.terminals.attach(info.id))
            await watch.probe.waitFor("READY")
            var events = f.hub.subscribe().makeAsyncIterator()

            await send(f, info.id, "exit 0")
            try await f.terminals.close(info.id)
            _ = await watch.end()
            #expect(await f.store.session(session.id)?.terminals == [])

            try await f.store.updateSession(session.id) { $0.name = "sentinel" }
            var states: [TerminalState?] = []
            while let event = await events.next() {
                guard case let .sessionUpserted(published) = event.event, published.id == session.id else { continue }
                if published.name == "sentinel" { break }
                states.append(published.terminals.first?.state)
            }
            // Either the removal alone, or the exit and then the removal; never anything after the removal.
            #expect(states == [nil] || states == [.exited, nil])
            try await f.store.updateSession(session.id) { $0.name = "main" }
        }
        #expect(f.registry.live.isEmpty)
    }
}
