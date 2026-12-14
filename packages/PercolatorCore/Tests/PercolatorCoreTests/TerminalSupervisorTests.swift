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

/// `json` as the global config, keeping the fake `claude` as its binary (a session's create refuses a provider that can't run).
private func writeConfig(_ f: ManagerFixture, _ json: String) throws {
    var object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    object["claude"] = ["binaryPath": f.fake.executable.path]
    try JSONSerialization.data(withJSONObject: object).write(to: f.paths.configFile)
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

@Suite(.timeLimit(.minutes(3))) struct TerminalSupervisorTests {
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
        // On disk before the shell starts (#646: a durable write, never write-behind): a crash now still knows it.
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(session.id)?.terminals.map(\.id) == [info.id])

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
    func archivingAfterTheTerminalsShutDownStillRemovesTheirEntries() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.manager.openTerminal(openParams(session))
        await f.manager.beginShutdown()
        await f.terminals.shutdown()
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(archived.terminals.isEmpty, "restoreAll skips archived sessions, so nothing may stay behind")
        #expect(try #require(await f.store.session(session.id)).terminals.isEmpty)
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
        let f = try await ManagerFixture.make(upsertWindow: .zero)  // the exact upserts a terminal publishes (#630)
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
        let f = try await ManagerFixture.make(upsertWindow: .zero)  // the exact upserts a terminal publishes (#630)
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

    /// Typing provenance (#491): input that reaches a terminal records its typist; closing the terminal forgets it.
    @Test(.timeLimit(.minutes(1)))
    func inputRecordsItsTypistAndCloseForgetsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(openParams(session))
        let watch = Watch(try await f.terminals.attach(info.id))
        await watch.probe.waitFor("READY")
        let typists = f.terminals.typists
        #expect(await f.terminals.write(Data("echo hi\n".utf8), to: info.id, by: .unverifiedLocal))
        #expect(typists.provenance(for: info.id) == ", after typing from a program outside the Percolator app")
        try await f.terminals.close(info.id)
        #expect(typists.provenance(for: info.id) == nil)
        #expect(typists.count == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func inputThatDoesntReachATerminalRecordsNoTypist() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let ghost = TerminalID(host: HostID(rawValue: "t"), local: "ghost")
        #expect(await f.terminals.write(Data("x".utf8), to: ghost, by: .unverifiedLocal) == false)
        #expect(f.terminals.typists.count == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func closingAStoredTerminalWithNoLiveProcessRemovesItFromTheSession() async throws {
        // The exact upserts (#630): with a window, the `[stale]` upsert can be held and go out after the subscribe (#832).
        let f = try await ManagerFixture.make(upsertWindow: .zero)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // As after a daemon restart: the session says running, but this run never opened it.
        let stale = TerminalInfo(id: TerminalID(host: ManagerFixture.host), name: "shell", command: nil, cwd: f.repo.path, createdAt: ManagerFixture.now)
        try await f.store.updateSession(session.id) { $0.terminals = [stale] }
        var events = f.hub.subscribe().makeAsyncIterator()
        // An unrelated upsert of the session still carrying the stale terminal (#832: a background update under load).
        try await f.store.updateSession(session.id) { $0.name = "busy" }

        try await f.terminals.close(stale.id)
        #expect(await f.store.session(session.id)?.terminals == [])
        // Everything this session published since subscribing, up to a sentinel: the busy upsert, then the close's one.
        try await f.store.updateSession(session.id) { $0.name = "sentinel" }
        var sawTerminals: [[TerminalInfo]] = []
        while let event = await events.next() {
            guard case let .sessionUpserted(published) = event.event, published.id == session.id else { continue }
            if published.name == "sentinel" { break }
            sawTerminals.append(published.terminals)
        }
        #expect(sawTerminals == [[stale], []])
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
        await f.store.flush()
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
        let f = try await ManagerFixture.make(upsertWindow: .zero)  // the exact upserts a terminal publishes (#630)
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

    @Test(.timeLimit(.minutes(1)))
    func opensInOneSessionRunConcurrently() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let infos = try await withThrowingTaskGroup(of: TerminalInfo.self) { group in
            for _ in 0 ..< 4 { group.addTask { try await f.manager.openTerminal(openParams(session)) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(infos.map(\.id)).count == 4)
        #expect(await f.store.session(session.id)?.terminals.count == 4)
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func anExclusiveOperationAndTerminalWorkRefuseEachOther() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.manager.beginOperation(on: session.id)
        await expectProtocolError(.sessionBusy) { try await f.manager.openTerminal(openParams(session)) }
        await f.manager.endOperation(on: session.id)
        let info = try await f.manager.openTerminal(openParams(session))
        #expect(info.state == .running)
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func restartingAnExitedTerminalKeepsItsIDAndScrollbackAndStartsANewShell() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(openParams(session))
        let first = Watch(try await f.terminals.attach(info.id))
        await first.probe.waitFor("READY")
        #expect(await f.terminals.write(Data("exit 3\n".utf8), to: info.id, by: .unverifiedLocal))
        #expect(await first.end() == .exited)
        #expect(f.terminals.typists.count == 1)

        let restarted = try await f.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 100, rows: 30))
        // The new shell never got the old one's input (#491).
        #expect(f.terminals.typists.provenance(for: info.id) == nil)
        #expect(restarted.id == info.id)
        #expect(restarted.state == .running)
        #expect(restarted.exitCode == nil && restarted.signal == nil)
        let stored = try #require(await f.store.session(session.id)?.terminals.first)
        #expect(stored.state == .running && stored.exitCode == nil)

        let second = Watch(try await f.terminals.attach(info.id))
        // The marker turns off whatever modes the exited program left on, before the new shell prints anything.
        #expect(TerminalSupervisor.restartedMarker.hasPrefix(TerminalModeReset.sequence))
        #expect(await second.probe.waitFor(TerminalSupervisor.restartedMarker))
        await second.probe.waitFor("READY")
        await send(f, info.id, "echo again")
        await second.probe.waitFor("again")
        // Exiting again is recorded as before.
        await send(f, info.id, "exit 4")
        #expect(await second.end() == .exited)
        #expect(await f.store.session(session.id)?.terminals.first?.exitCode == 4)
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func restartIsRefusedForARunningOrUnknownTerminal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(openParams(session))
        await expectProtocolError(.invalidRequest) {
            try await f.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 80, rows: 24))
        }
        await expectProtocolError(.notFound) {
            try await f.manager.restartTerminal(TerminalRestartParams(terminalID: TerminalID(host: ManagerFixture.host), cols: 80, rows: 24))
        }
        await f.terminals.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func restartLooksThePresetUpAgain() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f, #"{"terminals": [{"name": "build", "command": "make old"}]}"#)
        let session = try await f.rootSession()
        let info = try await f.manager.openTerminal(openParams(session, preset: "build"))
        #expect(info.preset == "build")
        let first = Watch(try await f.terminals.attach(info.id))
        await first.probe.waitFor("RUN:make old")
        await send(f, info.id, "exit 0")
        #expect(await first.end() == .exited)

        try writeConfig(f, #"{"terminals": [{"name": "build", "command": "make new"}]}"#)
        let restarted = try await f.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 80, rows: 24))
        #expect(restarted.command == "make new")
        await Watch(try await f.terminals.attach(info.id)).probe.waitFor("RUN:make new")
        #expect(await f.store.session(session.id)?.terminals.first?.command == "make new")

        await send(f, info.id, "exit 0")
        try await Task.sleep(for: .milliseconds(200))
        try writeConfig(f, #"{"terminals": []}"#)
        await expectProtocolError(.invalidRequest) {
            try await f.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 80, rows: 24))
        }
        #expect(await f.store.session(session.id)?.terminals.first?.state == .exited)
        await f.terminals.shutdown()
    }

    /// A second supervisor over the same store, as after a daemon restart.
    private func nextSupervisor(_ f: ManagerFixture, environment: @escaping @Sendable () async -> [String: String]) -> TerminalSupervisor {
        TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: environment, shell: f.shell.executable, registry: ProcessGroupRegistry(), paths: f.paths, now: { ManagerFixture.now }
        )
    }

    @Test(.timeLimit(.minutes(1)))
    func restoreRunsTheCurrentPresetAndMarksTheTerminalRestored() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f, #"{"terminals": [{"name": "build", "command": "make old"}, {"name": "gone", "command": "x"}]}"#)
        let session = try await f.rootSession()
        let kept = try await f.manager.openTerminal(openParams(session, preset: "build"))
        let deleted = try await f.manager.openTerminal(openParams(session, preset: "gone"))
        let plain = try await f.manager.openTerminal(openParams(session))
        await f.terminals.shutdown()

        try writeConfig(f, #"{"terminals": [{"name": "build", "command": "make new"}]}"#)
        let home = f.temp.url.path
        let next = nextSupervisor(f) { ["PATH": "/usr/bin:/bin", "HOME": home] }
        await next.restoreAll()

        await Watch(try await next.attach(kept.id)).probe.waitFor("RUN:make new")
        let stored = try #require(await f.store.session(session.id))
        let byID = Dictionary(uniqueKeysWithValues: stored.terminals.map { ($0.id, $0) })
        #expect(byID[kept.id]?.command == "make new")
        #expect(byID[kept.id]?.state == .running)
        #expect(byID[kept.id]?.restoredAt == ManagerFixture.now)
        #expect(byID[plain.id]?.restoredAt == ManagerFixture.now)
        // A deleted preset isn't run stale: the terminal comes back exited with the reason in its scrollback.
        #expect(byID[deleted.id]?.state == .exited)
        #expect(byID[deleted.id]?.exitCode == 127)
        #expect(byID[deleted.id]?.restoredAt == nil)
        await Watch(try await next.attach(deleted.id)).probe.waitFor("no longer exists")
        await next.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func restoreResolvesTheEnvironmentOncePerRun() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        for _ in 0 ..< 3 { _ = try await f.manager.openTerminal(openParams(session)) }
        await f.terminals.shutdown()

        let calls = Mutex(0)
        let home = f.temp.url.path
        let next = nextSupervisor(f) {
            calls.withLock { $0 += 1 }
            return ["PATH": "/usr/bin:/bin", "HOME": home]
        }
        await next.restoreAll()
        #expect(calls.withLock { $0 } == 1)
        await next.shutdown()
    }

    /// The foreground program (#1392): looked up only after output or input, the interval after it; the shell's own group
    /// is read too (at its prompt it names nothing, after an `exec` it is the program); a job is read, bounded and stored
    /// on the running terminal; exit clears it.
    @Test(.timeLimit(.minutes(1)))
    func theForegroundProgramIsLookedUpAfterOutputAndClearedAtExit() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        let clock = ManualClock()
        let reads = Mutex<[pid_t]>([])
        let answer = Mutex<[String]?>(nil)
        let supervisor = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { CoverageEnvironment.adding(to: ["PATH": "/usr/bin:/bin"]) }, shell: f.shell.executable, registry: ProcessGroupRegistry(),
            programClock: clock, programReader: { group in
                reads.withLock { $0.append(group) }
                return answer.withLock { $0 }
            }
        )
        let info = try await supervisor.open(openParams(session), session: session, project: project)
        let watch = Watch(try await supervisor.attach(info.id, answersQueries: false))
        await watch.probe.waitFor("READY")
        func program() async -> [String]? { await f.store.session(session.id)?.terminals.first?.program }

        // At its prompt: checked after the interval, the shell's own group read; it names nothing.
        await clock.waitForSleepers(1)
        clock.advance(by: TerminalSupervisor.programCheckInterval)
        #expect(await waitFor { reads.withLock { !$0.isEmpty } })
        let shell = try #require(reads.withLock { $0 }.first)
        #expect(reads.withLock { $0.count } == 1)
        #expect(await program() == nil)

        // The shell exec'd a program (`exec ssh host`): same group, now that program.
        answer.withLock { $0 = ["ssh"] }
        #expect(await supervisor.write(Data("echo hi\n".utf8), to: info.id, by: .person))
        await watch.probe.waitFor("hi")
        await clock.waitForSleepers(1)
        clock.advance(by: TerminalSupervisor.programCheckInterval)
        #expect(await waitFor { await program() == ["ssh"] })
        #expect(reads.withLock { $0 }.last == shell)
        #expect(await waitFor { clock.sleeperCount == 0 })

        answer.withLock { $0 = ["vim", "\u{07}"] }
        #expect(await supervisor.write(Data("fgjob\n".utf8), to: info.id, by: .person))
        await watch.probe.waitFor("FG:")
        await clock.waitForSleepers(1)
        clock.advance(by: TerminalSupervisor.programCheckInterval)
        // Read from the job's group, bounded before it is stored.
        #expect(await waitFor { await program() == ["vim"] })
        let job = try #require(reads.withLock { $0 }.last)
        #expect(job != shell)

        // Input alone (a job that ended or started without printing) makes it look again; a change is published.
        answer.withLock { $0 = nil }
        #expect(await supervisor.write(Data("x".utf8), to: info.id, by: .person))
        await clock.waitForSleepers(1)
        clock.advance(by: TerminalSupervisor.programCheckInterval)
        #expect(await waitFor { await program() == nil })
        #expect(reads.withLock { $0.count } == 4)

        kill(job, SIGKILL)
        await supervisor.halt([info.id])
        #expect(await watch.end() == .exited)
        let stored = try #require(await f.store.session(session.id)?.terminals.first)
        #expect(stored.state == .exited)
        #expect(stored.program == nil)
        await supervisor.shutdown()
    }
}

