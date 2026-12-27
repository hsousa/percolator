import Foundation
import Testing
import PercolatorProtocol
import PercolatorStore
import PercolatorClient
@testable import PercolatorCore

@Suite(.serialized, .timeLimit(.minutes(1))) struct DaemonIntegrationTests {
    /// `stop` tells sign-ins the daemon is stopping before the server drains: the connections ending then must not read as
    /// clients abandoning the new accounts they were signing in.
    @Test(.timeLimit(.minutes(1)))
    func stoppingKeepsANewAccountWhoseSignInWasRunning() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeClaude.make(in: temp.url)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        try Data(#"{"claude": {"binaryPath": "\#(fake.executable.path)"}}"#.utf8).write(to: paths.configFile)
        let environment = fake.environment.merging(["PATH": "/usr/bin:/bin", "HOME": temp.url.path]) { _, new in new }
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { environment }, terminalShell: nil, registry: ProcessGroupRegistry()
        )
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .account(work) = try await client.request(.accountCreate(AccountCreateParams(label: "Work"))) else {
            Issue.record("expected an account"); await daemon.stop(); return
        }
        try fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        guard case .accountLoginURL = try await client.request(.accountLogin(AccountLoginParams(accountID: work.id, isNewAccount: true))) else {
            Issue.record("expected a sign-in link"); await daemon.stop(); return
        }

        await daemon.stop()
        let accounts = AccountStore(
            root: paths.accountsRoot, database: try testDatabase(in: paths.root), sharedClaudeDirectory: temp.url.appending(path: "claude-home", directoryHint: .isDirectory),
            sharedClaudeJSON: temp.url.appending(path: "claude.json"), sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        await accounts.load()
        #expect(await accounts.account(work.id) != nil)
    }

    /// `project` as its add first publishes it, before its workspace (#1635).
    private static func withoutWorkspace(_ project: Project) -> Project {
        var bare = project
        bare.workspaceSessionID = nil
        return bare
    }

    @Test(.timeLimit(.minutes(1)))
    func clientsCreateSessionsAndSeeEachOthersEvents() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        defer { await daemon.stop() }

        let socketAttributes = try FileManager.default.attributesOfItem(atPath: paths.socket.path)
        #expect((socketAttributes[.posixPermissions] as? Int) == 0o600)

        let (alice, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await alice.close() } }
        #expect(welcome.snapshot.projects.isEmpty)
        #expect(welcome.hostID == daemon.hostID)
        let (bob, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await bob.close() } }
        var bobEvents = bob.events.makeAsyncIterator()

        guard case let .project(project) = try await alice.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
            Issue.record("expected project"); return
        }
        let create = SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: .newWorktree(branch: nil, baseRef: nil))
        guard case let .sessionCreated(sessionCreated) = try await alice.request(.sessionCreate(create)), case let session = sessionCreated.session else {
            Issue.record("expected session"); return
        }
        guard case let .worktree(path, branch, _, owned) = session.workspace else {
            Issue.record("expected worktree"); return
        }
        #expect(branch == "fix-sync")
        #expect(owned)
        #expect(FileManager.default.fileExists(atPath: path))

        // The project arrives, then its workspace (#1635).
        #expect(await bobEvents.next()?.event == .projectUpserted(Self.withoutWorkspace(project)))
        #expect(await bobEvents.nextSkippingSidebarAndPoolCounts()?.event == .projectUpserted(project))
        guard case let .sessionUpserted(workspace)? = await bobEvents.nextSkippingSidebarAndPoolCounts()?.event else {
            Issue.record("expected the workspace"); return
        }
        #expect(workspace.id == project.workspaceSessionID)
        // #667: shown as `.creating` before its checkout, then the ready session.
        guard case let .sessionUpserted(creating)? = await bobEvents.nextSkippingSidebarAndPoolCounts()?.event else {
            Issue.record("expected the creating session"); return
        }
        #expect(creating.id == session.id)
        #expect(creating.status == .creating)
        #expect(await bobEvents.nextSkippingSidebarAndPoolCounts()?.event == .sessionUpserted(session))

        let failure = try await alice.request(.sessionCreate(SessionCreateParams(projectID: ProjectID(host: daemon.hostID, local: "nope"), name: "x", workspace: .root)))
        guard case let .failure(error) = failure else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    /// With the service on, a client sees a session's derived `git` arrive as a pushed `sessionUpserted`.
    @Test(.timeLimit(.minutes(1)))
    func aSubscribedClientReceivesSessionGit() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, gitStatus: true)
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        var events = client.events.makeAsyncIterator()

        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
            Issue.record("expected project"); return
        }
        let create = SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: .newWorktree(branch: nil, baseRef: nil))
        guard case let .sessionCreated(created) = try await client.request(.sessionCreate(create)) else {
            Issue.record("expected session"); return
        }
        var git: GitSummary?
        while git == nil, let event = await events.next() {
            if case let .sessionUpserted(session) = event.event, session.id == created.session.id { git = session.git }
        }
        #expect(git?.branch == "fix-sync")
        #expect(git?.dirtyFiles == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func stateSurvivesDaemonRestart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))

        let first = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await first.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        _ = try await client.request(.projectAdd(ProjectAddParams(path: folder.path)))
        await client.close()
        await first.stop()

        let second = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await second.start()
        defer { await second.stop() }
        let (again, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        #expect(welcome.snapshot.projects.map(\.name) == ["notes"])
    }

    /// #646: `stop` writes the session changes still inside their save delay, so a restart right after keeps them.
    @Test(.timeLimit(.minutes(1)))
    func stopWritesPendingSessionChanges() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))

        let first = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await first.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        guard let homeID = try await client.addProjectWithRootSession(path: folder.path)?.session else {
            Issue.record("expected a project with a home"); await client.close(); await first.stop(); return
        }
        // A layout change is write-behind and nothing at startup recomputes it.
        // The home's bottom region starts collapsed.
        guard case let .session(home) = try await client.request(.layoutApply(LayoutApplyParams(sessionID: homeID, ops: [.setCollapsed(.bottom, false)]))) else {
            Issue.record("expected session"); await client.close(); await first.stop(); return
        }
        #expect(!home.effectiveLayout.isCollapsed(.bottom))
        await client.close()
        await first.stop()

        let second = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await second.start()
        defer { await second.stop() }
        let (again, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        #expect(welcome.snapshot.sessions.first { $0.id == homeID }?.effectiveLayout.isCollapsed(.bottom) == false)
    }

    /// A `Daemon` is one-shot: `start` after `stop` throws `.stopped` before any work, so it can't reap the ledger, take
    /// the socket or restore terminals under a newer daemon that now holds the home's lock.
    @Test(.timeLimit(.minutes(1)))
    func startAfterStopIsRefusedBeforeAnyWork() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))

        let first = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await first.start()
        await first.stop()
        await first.stop()

        // A fresh daemon on the same home starts fine once the first stopped.
        let second = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await second.start()
        defer { await second.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        _ = try await client.request(.projectAdd(ProjectAddParams(path: folder.path)))
        await client.close()

        await #expect(throws: DaemonError.stopped) { try await first.start() }
        await first.stop()
        // The second daemon still owns its lock and socket, untouched by the refused start.
        #expect(throws: DaemonError.alreadyRunning(lockPath: paths.lockFile.path)) { _ = try SingleInstanceLock(path: paths.lockFile.path) }
        let (again, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        #expect(welcome.snapshot.projects.map(\.name) == ["notes"])
    }

    /// `start` mirrors the stored global default account into the Welcome snapshot (#142).
    @Test(.timeLimit(.minutes(1)))
    func startRestoresTheGlobalDefaultAccount() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let database = try testDatabase(in: paths.root)
        let accounts = AccountStore(
            root: paths.accountsRoot, database: database, sharedClaudeDirectory: temp.url.appending(path: "claude-home", directoryHint: .isDirectory),
            sharedClaudeJSON: temp.url.appending(path: "claude.json"), sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        await accounts.load()
        let work = try await accounts.create(label: "Work")
        _ = try await accounts.setDefault(work.id)
        try database.close()

        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        #expect(welcome.snapshot.defaultAccountID == work.id)
        #expect(welcome.snapshot.accounts.filter { !Account.isSystem($0.id) }.map(\.id) == [work.id])
        #expect(welcome.snapshot.accounts.filter { Account.isSystem($0.id) }.map(\.id) == [Account.defaultID, "default:codex"])
    }

    /// `start` puts the registered providers in the Welcome snapshot (#220): Claude, unavailable here without a binary.
    @Test(.timeLimit(.minutes(1)))
    func theWelcomeCarriesTheProviders() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let daemon = try await Daemon(paths: paths, version: "test", environment: { ["PATH": "/nonexistent", "HOME": temp.url.path] })
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        let claude = try #require(welcome.snapshot.providers.first)
        #expect(welcome.snapshot.providers.map(\.id) == [.claude, .codex])
        #expect(claude.displayName == "Claude")
        #expect(!claude.available)
        #expect(claude.unavailableReason == ClaudeProvider().missingBinaryMessage)
        #expect(claude.effortLevels == AgentSettings.effortLevels)
    }

    /// `project.rename` over the socket (#115): the answer and the stored state carry the new name, the home's too.
    @Test(.timeLimit(.minutes(1)))
    func projectRenameRoundTripsAndRenamesTheHome() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let (project, sessionID)? = try await client.addProjectWithRootSession(path: folder.path) else {
            Issue.record("expected project"); return
        }
        guard case let .project(renamed) = try await client.request(.projectRename(ProjectRenameParams(projectID: project.id, name: "  Journal "))) else {
            Issue.record("expected project"); return
        }
        #expect(renamed.name == "Journal")
        await client.close()

        let (again, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        #expect(welcome.snapshot.projects.map(\.name) == ["Journal"])
        // Its sessions keep their names (#893).
        #expect(welcome.snapshot.sessions.first { $0.id == sessionID }?.name == "notes")
        guard case let .failure(error) = try await again.request(.projectRename(ProjectRenameParams(projectID: project.id, name: "   "))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .invalidRequest)
    }

    /// `start` restores usage limits (#138): one that reset while the daemon was down is gone at the next start.
    @Test(.timeLimit(.minutes(1)))
    func startClearsALimitThatResetWhileTheDaemonWasDown() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))

        let first = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await first.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: folder.path))),
              case let .sessionCreated(sessionCreated) = try await client.request(
                .sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("setup failed"); await client.close(); await first.stop(); return
        }
        await client.close()
        await first.stop()

        let state = StateStore(paths: paths, hub: EventHub())
        _ = try await state.load()
        let passed = AgentLimit(kind: .session, resetsAt: Date(timeIntervalSince1970: 1_000_000))
        try await state.updateSession(session.id) { $0.agents[0].limit = passed }
        #expect(await state.session(session.id)?.agents[0].limit == passed)

        let second = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await second.start()
        defer { await second.stop() }
        let (again, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        let restored = try #require(welcome.snapshot.sessions.first { $0.id == session.id })
        #expect(restored.agents[0].limit == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func secondDaemonIsRejectedBeforeTouchingStateAndFirstKeepsServing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        func expectRefusal() async {
            await #expect(throws: DaemonError.alreadyRunning(lockPath: paths.lockFile.path)) {
                _ = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
            }
        }
        // A used home whose lock is held with no daemon behind it: a serving one writes in the background, which would
        // read as the second one's doing (#1038).
        let earlier = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await earlier.start()
        await earlier.stop()
        let lock = try SingleInstanceLock(path: paths.lockFile.path)
        let before = try stateFingerprint(paths)
        try #require(!before.isEmpty)
        await expectRefusal()
        let after = try stateFingerprint(paths)
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        #expect(changed == [], "the refused daemon touched these")
        lock.release()

        let first = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await first.start()
        defer { await first.stop() }
        await expectRefusal()
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        #expect(welcome.hostID == first.hostID)
    }

    @Test(.timeLimit(.minutes(1)))
    func lockIsReleasedOnStopAndSocketIsReplacedUnconditionally() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let first = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await first.start()
        await first.stop()
        // A stale socket file (e.g. after a crash) is simply replaced once the lock is ours.
        try "stale".write(to: paths.socket, atomically: true, encoding: .utf8)
        let second = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await second.start()
        defer { await second.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func startEnforcesPrivateRootPermissions() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let daemon = try await Daemon(paths: PercolatorPaths(root: root), version: "test", environment: StubClaude.environment)
        defer { await daemon.stop() }
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o700)
    }

    @Test(.timeLimit(.minutes(1)))
    func requestsBeforeHelloAreRejected() async throws {
        let (daemon, paths, temp) = try await startedDaemon()
        defer { await daemon.stop(); temp.remove() }
        let raw = try await SocketTransport.connect(unixPath: paths.socket.path)
        defer { raw.cancel() }
        var responses = raw.frames.makeAsyncIterator()
        // A daemon's first frame on a local connection is its nonce (#515), before any hello.
        guard case .connectionNonce = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected the nonce first"); return
        }

        try await raw.send(Envelope.request(id: 1, .projectAdd(ProjectAddParams(path: "/tmp"))).frame())
        guard case let .response(id, .failure(error)) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected failure"); return
        }
        #expect(id == 1)
        #expect(error.code == .invalidRequest)
        #expect(error.message == "hello required")

        try await raw.send(Envelope.request(id: 2, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))).frame())
        guard case .response(_, .welcome) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected welcome"); return
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func malformedRequestGetsInvalidRequestAndConnectionStaysUsable() async throws {
        let (daemon, paths, temp) = try await startedDaemon()
        defer { await daemon.stop(); temp.remove() }
        let raw = try await SocketTransport.connect(unixPath: paths.socket.path)
        defer { raw.cancel() }
        var responses = raw.frames.makeAsyncIterator()
        guard case .connectionNonce = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected the nonce first"); return
        }

        let bogus = #"{"id":7,"method":"does.not.exist","params":{},"type":"req"}"#
        try await raw.send(Frame(kind: .control, payload: Data(bogus.utf8)))
        guard case let .response(id, .failure(error)) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected failure"); return
        }
        #expect(id == 7)
        // An unknown method is a newer client's (#1142): `unsupported`, not a malformed request.
        #expect(error.code == .unsupported)

        let malformed = #"{"id":9,"method":"project.add","params":{"nope":1},"type":"req"}"#
        try await raw.send(Frame(kind: .control, payload: Data(malformed.utf8)))
        guard case let .response(badID, .failure(bad)) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected failure"); return
        }
        #expect(badID == 9)
        #expect(bad.code == .invalidRequest)

        try await raw.send(Envelope.request(id: 8, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))).frame())
        guard case let .response(id: again, .welcome) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected welcome"); return
        }
        #expect(again == 8)
    }

    private func startedDaemon() async throws -> (Daemon, PercolatorPaths, TempDir) {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        return (daemon, paths, temp)
    }

    /// Modification dates and contents of every regular file under the root except the live socket.
    private func stateFingerprint(_ paths: PercolatorPaths) throws -> [String: [UInt8]] {
        var result: [String: [UInt8]] = [:]
        let enumerator = FileManager.default.enumerator(at: paths.root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey])
        while let url = enumerator?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values.isRegularFile == true else { continue }
            let stamp = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            result[url.path] = Array(try Data(contentsOf: url)) + Array("\(stamp)".utf8)
        }
        return result
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingADaemonTwiceIsSafe() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        async let first: Void = daemon.stop()
        async let second: Void = daemon.stop()
        _ = await (first, second)
        await daemon.stop()
        let next = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        await next.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopEndsConnectedClients() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        defer { await daemon.stop() }

        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        await daemon.stop()

        var events = client.events.makeAsyncIterator()
        #expect(await events.next() == nil)
        await #expect(throws: (any Error).self) {
            _ = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func lateJoinerGetsWatermarkAndOnlyNewerEvents() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        defer { await daemon.stop() }

        let (alice, first) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await alice.close() } }
        // `start` awaits the remote listener's first bind, which publishes one `remote.status`: seq 1.
        #expect(first.seq == 1)
        let start = first.seq
        guard case let .project(project) = try await alice.request(.projectAdd(ProjectAddParams(path: folder.path))) else {
            Issue.record("expected project"); return
        }
        let (bob, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await bob.close() } }
        // project.upserted, sidebar (the project), then its workspace's project.upserted and session.upserted (#1635).
        #expect(welcome.seq == start + 4)
        #expect(welcome.snapshot.projects == [project])

        var bobEvents = bob.events.makeAsyncIterator()
        guard case let .sessionCreated(sessionCreated) = try await alice.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "s", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("expected session"); return
        }
        #expect(await bobEvents.next() == SequencedEvent(seq: start + 5, event: .sessionUpserted(session)))
        guard case .failure(let error) = try await bob.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .invalidRequest)
    }

    // MARK: Process group ledger at the daemon level

    private func ledgerPIDs(_ paths: PercolatorPaths) -> [Int]? {
        guard let data = try? Data(contentsOf: paths.processGroupsFile),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["entries"] as? [[String: Any]] else { return nil }
        return entries.compactMap { $0["pgid"] as? Int }
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentGroupRegistersThroughTheDaemonRegistryAndLeavesTheLedgerOnStop() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let registry = ProcessGroupRegistry()
        let home = setup.temp.url.path
        let daemon = try await Daemon(
            paths: setup.paths, version: "test", environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, terminalShell: nil,
            registry: registry, ledger: ProcessGroupLedger(url: setup.paths.processGroupsFile)
        )
        try await daemon.start()
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        try setup.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))) == .accepted)

        let groups = registry.live
        #expect(groups.count == 1)
        #expect(ledgerPIDs(setup.paths) == groups.map(Int.init))

        await daemon.stop()
        #expect(registry.live.isEmpty)
        #expect(ledgerPIDs(setup.paths) == [])
    }

    /// Only the first `stop` (the one holding the lock) writes the ledger: a later `stop`, or a refused `start`, leaves the
    /// file another daemon on the home may own by then untouched.
    @Test(.timeLimit(.minutes(1)))
    func aSecondStopLeavesTheLedgerAlone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        try await daemon.start()
        await daemon.stop()
        let foreign = Data("another daemon's ledger".utf8)
        try foreign.write(to: paths.processGroupsFile)
        await #expect(throws: DaemonError.stopped) { try await daemon.start() }
        await daemon.stop()
        #expect(try Data(contentsOf: paths.processGroupsFile) == foreign)
    }

    /// A second `start` before `stop` is refused before any work: it never reaps the running daemon's own groups (they are
    /// in its ledger) nor stops it; `start` after `stop` is still `.stopped`.
    @Test(.timeLimit(.minutes(1)))
    func aSecondStartIsRefusedWithoutReapingItsOwnGroups() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = ProcessGroupRegistry()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: registry,
            ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        try await daemon.start()
        let stray = try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["60"], environment: [:], currentDirectory: URL(fileURLWithPath: "/")
        ), registry: registry)
        #expect(ledgerPIDs(paths) == [Int(stray.pid)])

        await #expect(throws: DaemonError.alreadyStarted) { try await daemon.start() }
        #expect(kill(stray.pid, 0) == 0)
        #expect(ledgerPIDs(paths) == [Int(stray.pid)])
        // Still serving: the refused start didn't stop it.
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        await client.close()

        await daemon.stop()
        await #expect(throws: DaemonError.stopped) { try await daemon.start() }
        #expect(registry.killAll() == [stray.pid])
        _ = await stray.waitForExit()
        #expect(DaemonError.startupMessage(for: DaemonError.alreadyStarted) == "this daemon is already started")
    }

    @Test(.timeLimit(.minutes(1)))
    func stopWithAGroupStillLiveKeepsItInTheLedger() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = ProcessGroupRegistry()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: registry, ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        try await daemon.start()
        // Something the daemon doesn't supervise (and so can't stop) is in the registry when it shuts down.
        let stray = try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["60"], environment: [:], currentDirectory: URL(fileURLWithPath: "/")
        ), registry: registry)
        #expect(ledgerPIDs(paths) == [Int(stray.pid)])

        await daemon.stop()
        // The next start must still be able to reap it.
        #expect(ledgerPIDs(paths) == [Int(stray.pid)])
        // (Not observing any more, so cleaning up the stray leaves the file as the next daemon will find it.)
        #expect(registry.killAll() == [stray.pid])
        _ = await stray.waitForExit()
        #expect(ledgerPIDs(paths) == [Int(stray.pid)])
    }

    @Test(.timeLimit(.minutes(1)))
    func theHeartbeatDropsAGroupThatEmptiedUnnoticed() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = ProcessGroupRegistry()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: registry,
            ledger: ProcessGroupLedger(url: paths.processGroupsFile), heartbeatInterval: .milliseconds(20)
        )
        try await daemon.start()
        // A group id nobody has (a group that emptied without anything noticing).
        registry.register(2_000_000_000)
        #expect(await TerminalProbe.eventually { registry.live.isEmpty })
        #expect(ledgerPIDs(paths) == [])
        await daemon.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func forceStopKillsGroupsAndRemovesTheSocketFile() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = ProcessGroupRegistry()
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: registry)
        try await daemon.start()
        let stray = try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["60"], environment: [:], currentDirectory: URL(fileURLWithPath: "/")
        ), registry: registry)
        #expect(FileManager.default.fileExists(atPath: paths.socket.path))

        daemon.forceStop()
        #expect(!FileManager.default.fileExists(atPath: paths.socket.path))
        #expect(await stray.waitForExit() == .signaled(SIGKILL))
        await daemon.stop()
    }

    private static func createRootSession(_ client: DaemonClient, project: Project) async throws -> Session {
        guard case let .sessionCreated(sessionCreated) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            throw ProtocolError(code: .internalError, message: "expected session")
        }
        return session
    }

    @Test(.timeLimit(.minutes(1)))
    func layoutOperationsReachEveryClientAndSurviveARestart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let first = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await first.start()

        let (alice, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        let (bob, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        var bobEvents = bob.events.makeAsyncIterator()
        guard case let .project(project) = try await alice.request(.projectAdd(ProjectAddParams(path: repo.path))) else { Issue.record("expected project"); return }
        let session = try await Self.createRootSession(alice, project: project)
        // The project, its workspace, the session and what the sidebar makes of them.
        while let event = await bobEvents.next()?.event {
            if case .sessionUpserted(session) = event { break }
        }
        _ = await bobEvents.next() // sidebar (the session)

        let updated = try await alice.applyLayout(.openTab(.diff, in: .main, at: nil), to: session.id)
        #expect(updated.layout?.main.last == .diff)
        guard case let .sessionUpserted(seen)? = await bobEvents.next()?.event else { Issue.record("expected session.upserted"); return }
        #expect(seen.layout == updated.layout)

        await alice.close()
        await bob.close()
        await first.stop()
        let second = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await second.start()
        defer { await second.stop() }
        let (carol, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await carol.close() } }
        #expect(welcome.snapshot.sessions.first { $0.id == session.id }?.layout == updated.layout)
    }

    @Test func startupErrorsReadAsSentencesNotEnumDumps() {
        #expect(DaemonError.startupMessage(for: DaemonError.alreadyRunning(lockPath: "/x/daemon.lock")) == "already running (lock held: /x/daemon.lock)")
        #expect(DaemonError.startupMessage(for: ProtocolError(code: .internalError, message: "boom")) == "failed to start: boom")
        enum Odd: Error { case thing(Int) }
        #expect(DaemonError.startupMessage(for: Odd.thing(3)).hasPrefix("failed to start: "))
        #expect(!DaemonError.startupMessage(for: DaemonError.alreadyRunning(lockPath: "/x")).contains("alreadyRunning("))
        #expect(DaemonError.startupMessage(for: DaemonError.stopped) == "this daemon was stopped and can't start again; create a new one")
    }
}
