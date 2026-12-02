import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the demo scene runs beside its daemon (#1182): ended when the fixture stops.
final class DemoRuntime: @unchecked Sendable {
    var slotJobs: [FixtureSlotJob] = []
    var pageServer: DemoPageServer?
    var simulator: DemoSimulator?
    /// #1195: a daemon per remote host of the world, the Mac app pairs with each (`DemoSceneInfo.remotes`).
    var remotes: [FixtureDaemon] = []

    func stop() async {
        for job in slotJobs {
            job.stop()
            _ = await FixtureDaemon.waitForExit(job.owner, timeout: .seconds(10))
        }
        slotJobs = []
        pageServer?.stop()
        pageServer = nil
        for remote in remotes { await remote.stop() }
        remotes = []
        await simulator?.delete()
        simulator = nil
    }
}

/// `POST /daemons/demo` body: which real Mac parts the scene runs. Tests leave both off (no Xcode, no CEF host).
public struct DemoSceneOptions: Codable, Equatable, Sendable {
    /// The Goose Alarm app built and running on a simulator the harness creates (`DemoSimulator`).
    public var simulator: Bool
    /// The Plant Therapist page served on loopback and open in its session's browser tab.
    public var browser: Bool

    public init(simulator: Bool = true, browser: Bool = true) {
        self.simulator = simulator
        self.browser = browser
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        simulator = try container.decodeIfPresent(Bool.self, forKey: .simulator) ?? true
        browser = try container.decodeIfPresent(Bool.self, forKey: .browser) ?? true
    }
}

/// The harness's answer to `POST /daemons/demo`: how to point the Mac app at the scene.
public struct DemoSceneInfo: Codable, Equatable, Sendable {
    /// The harness's handle for `DELETE /daemons/<id>`.
    public var id: String
    /// The daemon's home: the Mac app runs with `PERCOLATOR_HOME` = this (and `-SkipDaemonRegistration`).
    public var home: String
    public var hostID: String
    /// Every session in world order (`DemoWorld.sessions`), host-qualified ids.
    public var sessions: [FixtureInfo.SessionInfo]
    /// The build queue's jobs (`<pool>:<seq>`) in world order.
    public var slotJobIDs: [String]
    public var pageURL: String?
    public var simulatorUDID: String?
    /// #1195: the world's remote hosts in world order, each a running daemon with an invitation the Mac app pairs from.
    public var remotes: [Remote]?

    public struct Remote: Codable, Equatable, Sendable {
        public var name: String
        /// An invitation link (`PairingLink`) to the remote's loopback listener; good for 5 minutes.
        public var link: String

        public init(name: String, link: String) {
            self.name = name
            self.link = link
        }
    }

    public init(
        id: String, home: String, hostID: String, sessions: [FixtureInfo.SessionInfo], slotJobIDs: [String], pageURL: String? = nil,
        simulatorUDID: String? = nil, remotes: [Remote]? = nil
    ) {
        self.remotes = remotes
        self.id = id
        self.home = home
        self.hostID = hostID
        self.sessions = sessions
        self.slotJobIDs = slotJobIDs
        self.pageURL = pageURL
        self.simulatorUDID = simulatorUDID
    }

    /// The command that opens the Mac app on the scene.
    public var launchCommand: String {
        "PERCOLATOR_HOME='\(home)' <Percolator.app>/Contents/MacOS/Percolator -SkipDaemonRegistration"
    }
}

extension FixtureDaemon {
    /// The demo world's global config: the recorded fake `claude` and the demo's fake `codex` (#1213), children start
    /// unasked (`sessions.planApproval`), the world's host name; otherwise as `configJSON`.
    static func demoConfigJSON(claude: String, codex: String, world: DemoWorld) throws -> Data {
        guard var config = try JSONSerialization.jsonObject(with: Data(configJSON(claude: claude).utf8)) as? [String: Any] else {
            throw FixtureError.unexpectedResponse("config")
        }
        config["codex"] = ["binaryPath": codex]
        config["sessions"] = ["planApproval": "allow"]
        config["host"] = ["name": world.hosts.local]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
    }

    /// Seeds `world`: its turns, one repo per project, the projects (tinted, grouped), every session with its turn (a
    /// child through its parent agent's `session.spawn`), seen unless `unread`, the diff session's edits left uncommitted,
    /// the terminal, the build queue, the browser page and simulator per `options`, then the remote hosts (#1195).
    /// Before `start` (#1213): the config, the turns and the providers' answers are in place and the catalog probes on,
    /// so the startup probe reads both providers from the fakes.
    func prepareDemo(_ world: DemoWorld) throws {
        try Self.demoConfigJSON(claude: Self.fakeClaude.path, codex: Self.fakeCodex.path, world: world)
            .write(to: home.appending(path: "config.json"))
        // One clock for both: a window's turns and probe answers name the same reset time.
        let now = Date()
        try DemoTurns.write(world, into: home, now: now)
        try DemoProviders.write(world, into: home, now: now)
        catalogProbes = true
    }

    /// After `prepareDemo` and `start`. `remoteTimeout`: each remote host's daemon start.
    func seedDemo(_ world: DemoWorld, options: DemoSceneOptions, remoteTimeout: Duration = .seconds(30)) async throws -> DemoSceneInfo {
        let runtime = DemoRuntime()
        demo = runtime
        var repos: [String: URL] = [:]
        for project in world.projects { repos[project.name] = try await makeDemoRepo(project, world: world) }

        let topLevel = try await withClient { client in try await self.addDemoProjects(world, repos: repos, client) }
        let ids = try await spawnDemoChildren(world, ids: topLevel)
        try await withClient { client in
            for session in world.sessions where session.turn != nil && session.unread != true {
                guard let id = ids[session.name] else { continue }
                _ = try await client.request(.sessionMarkSeen(SessionTarget(sessionID: id)))
            }
        }
        let checkouts = try await demoCheckouts(ids)
        try await leaveDiff(world, checkouts: checkouts, ids: ids)
        try await writeTerminal(world, session: ids[world.terminal.session])
        for job in world.slotJobs {
            guard let checkout = checkouts[job.session], let project = world.project(ofSession: job.session) else { continue }
            runtime.slotJobs.append(try FixtureSlotJob.start(
                slotHome: home.appending(path: "xcslot", directoryHint: .isDirectory), worktree: checkout.path, project: project.name,
                label: job.label, lines: job.lines, admitted: job.state == .running))
        }
        if options.browser { try await openPage(world, runtime: runtime, ids: ids) }
        if options.simulator { try await openSimulator(world, runtime: runtime, ids: ids, checkouts: checkouts) }
        // Last: an invitation lasts 5 minutes, and the simulator build above takes minutes in a VM.
        let remotes = try await startRemotes(world, runtime: runtime, timeout: remoteTimeout)
        return DemoSceneInfo(
            id: id, home: home.path, hostID: hostID,
            sessions: world.sessions.compactMap { session in ids[session.name].map { .init(id: $0.description, name: session.name) } },
            slotJobIDs: runtime.slotJobs.map(\.id), pageURL: runtime.pageServer?.url, simulatorUDID: runtime.simulator?.udid,
            remotes: remotes)
    }

    /// #1195: a daemon per remote host of the world (its home beside this one's), each with an invitation the Mac app
    /// pairs from, so the host switcher lists them connected. Held by `runtime` before it starts: a failed start is
    /// still torn down with the scene.
    private func startRemotes(_ world: DemoWorld, runtime: DemoRuntime, timeout: Duration) async throws -> [DemoSceneInfo.Remote] {
        var remotes: [DemoSceneInfo.Remote] = []
        for name in world.hosts.remotes {
            let remote = try FixtureDaemon(binary: binary, homeRoot: home.deletingLastPathComponent())
            runtime.remotes.append(remote)
            remotes.append(.init(name: name, link: try await remote.startAsDemoRemote(named: name, timeout: timeout)))
        }
        return remotes
    }

    /// Runs this daemon as a remote host named `name` (config `host.name`; nothing seeded) and returns an invitation link.
    func startAsDemoRemote(named name: String, timeout: Duration) async throws -> String {
        let claude = home.appending(path: "claude-stub").path
        guard var config = try JSONSerialization.jsonObject(with: Data(Self.configJSON(claude: claude).utf8)) as? [String: Any] else {
            throw FixtureError.unexpectedResponse("config")
        }
        config["host"] = ["name": name]
        try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]).write(to: home.appending(path: "config.json"))
        try await start(timeout: timeout)
        return try await withClient { client in
            switch try await client.request(.invitationCreate) {
            case .invitation(let invitation): return invitation.link
            case .failure(let error): throw error
            default: throw FixtureError.unexpectedResponse("invitation.create")
            }
        }
    }

    /// `home/repos/<name>` with `DemoFiles.repo` committed.
    private func makeDemoRepo(_ project: DemoWorld.Project, world: DemoWorld) async throws -> URL {
        let repo = home.appending(path: "repos/\(project.name)", directoryHint: .isDirectory)
        for (path, data) in DemoFiles.repo(project, world: world) {
            let file = repo.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        try await git(["init", "-b", "main"], in: repo)
        try await git(["add", "-A"], in: repo)
        try await git(
            ["-c", "user.name=Demo", "-c", "user.email=demo@example.com", "-c", "commit.gpgsign=false", "commit", "-m", "Initial commit"],
            in: repo)
        return repo
    }

    /// Adds every project (tinted, a root session each), groups them, then makes each top-level worktree session and runs
    /// each top-level turn. Returns session ids by name (children come later).
    private func addDemoProjects(_ world: DemoWorld, repos: [String: URL], _ client: DaemonClient) async throws -> [String: SessionID] {
        var ids: [String: SessionID] = [:]
        var groupOps: [SidebarOp] = []
        for (index, group) in world.groups.enumerated() {
            var projectIDs: [ProjectID] = []
            for project in group.projects {
                guard let repo = repos[project.name],
                      case let .project(added) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
                    throw FixtureError.unexpectedResponse("project.add \(project.name)")
                }
                projectIDs.append(added.id)
                let tint = UpdateProjectSettingParams(projectID: added.id, key: .tint, user: .set(.string(project.tint)))
                if case .failure(let error) = try await client.request(.projectUpdateSetting(tint)) { throw error }
                for session in project.sessions where session.parent == nil {
                    let workspace: WorkspaceRequest = session.workspace == .root ? .root : .newWorktree(branch: session.branch, baseRef: nil)
                    let params = SessionCreateParams(projectID: added.id, name: session.name, workspace: workspace)
                    guard case let .sessionCreated(created) = try await client.request(.sessionCreate(params)) else {
                        throw FixtureError.unexpectedResponse("session.create \(session.name)")
                    }
                    ids[session.name] = created.session.id
                    if let turn = session.turn { try await runDemoTurn(turn, client, in: created.session) }
                }
            }
            guard let host = projectIDs.first?.host else { continue }
            groupOps.append(.createGroup(GroupID(host: host), name: group.name, index: index, projectIDs: projectIDs))
        }
        guard case .sidebarLayout = try await client.request(.sidebarApply(SidebarApplyParams(ops: groupOps))) else {
            throw FixtureError.unexpectedResponse("sidebar.apply")
        }
        return ids
    }

    /// Prompts the session's agent and waits for the turn to end, or to ask (an approval, a question).
    private func runDemoTurn(_ turn: DemoWorld.Turn, _ client: DaemonClient, in session: Session) async throws {
        guard let agent = session.agents.first else { throw FixtureError.unexpectedResponse("session.create: no agent") }
        let events = try await client.subscribe(agent: agent.id).events
        try await client.prompt(turn.prompt, to: agent.id)
        try await Self.withDeadline(.seconds(60), "\(session.name)'s turn") {
            for await event in events {
                switch event.event {
                case .turnCompleted: return
                case .permissionRequested: return
                case .processExited(let exit): throw FixtureError.unexpectedResponse("the fake claude exited: \(exit)")
                default: continue
                }
            }
            try Task.checkCancellation()
            throw FixtureError.unexpectedResponse("the agent's stream ended before its turn did")
        }
    }

    /// `body`, or `FixtureError` naming `what` once `limit` passes (the body is cancelled): a seed never hangs.
    static func withDeadline<T: Sendable>(
        _ limit: Duration, _ what: String, _ body: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(for: limit)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else {
                throw FixtureError.unexpectedResponse("\(what) took longer than \(limit)")
            }
            return value
        }
    }

    /// Each child session: its parent's agent calls `session.spawn` (its own tool connection and token, as the
    /// `percolator` MCP server would), the child is renamed as the world names it, then its turn runs to its end or ask.
    private func spawnDemoChildren(_ world: DemoWorld, ids: [String: SessionID]) async throws -> [String: SessionID] {
        var ids = ids
        for session in world.sessions {
            guard let parentName = session.parent, let parent = ids[parentName], let turn = session.turn else { continue }
            let env = try await mcpEnvironment(for: parent, timeout: .seconds(30))
            guard let socket = env["PERCOLATOR_MCP_SOCKET"], let token = env["PERCOLATOR_MCP_TOKEN"] else {
                throw FixtureError.unexpectedResponse("the parent agent's MCP config")
            }
            let (tool, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: socket), clientKind: .tool, token: token)
            let response: Response
            do {
                response = try await tool.request(.sessionSpawn(SessionSpawnParams(sessionID: parent, prompt: turn.prompt)))
                await tool.close()
            } catch {
                await tool.close()
                throw error
            }
            guard case let .sessionCreated(created) = response else {
                throw FixtureError.unexpectedResponse("session.spawn \(session.name): \(response)")
            }
            if let error = created.promptError { throw error }
            ids[session.name] = created.session.id
            try await withClient { client in
                let rename = SessionRenameParams(sessionID: created.session.id, name: session.name)
                if case .failure(let error) = try await client.request(.sessionRename(rename)) { throw error }
            }
            try await waitUntilAsking(created.session.id, waits: turn.approval != nil || turn.question != nil)
        }
        return ids
    }

    /// Polls the daemon's snapshot until `session`'s turn asks (`waits`) or its agent is idle again.
    private func waitUntilAsking(_ session: SessionID, waits: Bool, timeout: Duration = .seconds(30)) async throws {
        let deadline = ContinuousClock.now + timeout
        var last = "not listed"
        while ContinuousClock.now < deadline {
            let (client, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
            await client.close()
            if let found = welcome.snapshot.sessions.first(where: { $0.id == session }) {
                if waits ? found.firstPendingRequest != nil : found.status == .idle && found.unread { return }
                last = "status \(found.status), agents \(found.agents.map { "\($0.turn.map(String.init(describing:)) ?? "no turn"), exit \(String(describing: $0.lastExit))" })"
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw FixtureError.unexpectedResponse("\(session) never reached its turn's end (\(last)); log:\n\(logText().suffix(3000))")
    }

    /// Every session's checkout (root = the project's repo, worktree = its path), by session name.
    private func demoCheckouts(_ ids: [String: SessionID]) async throws -> [String: URL] {
        let (client, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        await client.close()
        let projects = Dictionary(uniqueKeysWithValues: welcome.snapshot.projects.map { ($0.id, $0) })
        var checkouts: [String: URL] = [:]
        for (name, id) in ids {
            guard let session = welcome.snapshot.sessions.first(where: { $0.id == id }) else { continue }
            switch session.workspace {
            case .root: if let project = projects[session.projectID] { checkouts[name] = URL(fileURLWithPath: project.path) }
            case .worktree(let path, _, _, _): checkouts[name] = URL(fileURLWithPath: path)
            }
        }
        return checkouts
    }

    /// The diff session's turn's edits and the big goose, uncommitted in its checkout; its Diff tab opened beside the agent.
    private func leaveDiff(_ world: DemoWorld, checkouts: [String: URL], ids: [String: SessionID]) async throws {
        guard let checkout = checkouts[world.diff.session], let project = world.project(ofSession: world.diff.session),
              let session = ids[world.diff.session] else { return }
        let base = DemoFiles.repo(project, world: world)
        var edited = DemoFiles.applyingEdits(of: world.session(named: world.diff.session)?.turn, to: base)
        edited[world.diff.image] = DemoFiles.goosePNG(size: world.diff.bigSize)
        for (path, data) in edited where base[path] != data { try data.write(to: checkout.appending(path: path)) }
        try await withClient { client in _ = try await client.applyLayout(.openTab(.diff, in: .side, at: nil), to: session) }
    }

    /// A terminal in `session` holding the world's lines (the fake shell echoes what it is sent).
    private func writeTerminal(_ world: DemoWorld, session: SessionID?) async throws {
        guard let session, let last = world.terminal.lines.last else { return }
        try await withClient { client in
            let terminal = try await client.openTerminal(session: session, cols: 100, rows: 30)
            let events = try await client.subscribe(terminal: terminal.id).events
            try await Self.fill(terminal.id, lines: world.terminal.lines, last: last, client: client, events: events)
        }
    }

    /// Sends `lines` once the fake shell says `READY`, returns once `last` came back; bounded by a deadline.
    private static func fill(
        _ terminal: TerminalID, lines: [String], last: String, client: DaemonClient, events: AsyncStream<TerminalEvent>
    ) async throws {
        try await withDeadline(.seconds(30), "the terminal's lines") {
            var output = Data()
            var sent = false
            for await event in events {
                guard case .output(let bytes) = event else { break }
                output.append(bytes)
                let text = String(decoding: output, as: UTF8.self)
                if !sent, text.contains("READY") {
                    sent = true
                    try await client.sendInput(Data(lines.map { $0 + "\r" }.joined().utf8), to: terminal)
                } else if sent, text.contains(last) {
                    return
                }
            }
            throw FixtureError.unexpectedResponse("the terminal ended before it showed its lines")
        }
    }

    /// The Plant Therapist page on loopback, open in its session's browser tab (the person's open: no site prompt).
    private func openPage(_ world: DemoWorld, runtime: DemoRuntime, ids: [String: SessionID]) async throws {
        guard let session = ids[world.browser.session], let page = world.project(ofSession: world.browser.session)?.page else { return }
        let server = try await DemoPageServer.start(page: Data(DemoFiles.html(page).utf8))
        runtime.pageServer = server
        try await withClient { client in
            let response = try await client.request(.browserOpen(BrowserOpenParams(sessionID: session, url: server.url)))
            if case .failure(let error) = response { throw error }
        }
    }

    /// Goose Alarm built from the simulator session's checkout, running on a new device, open in that session's tab.
    private func openSimulator(
        _ world: DemoWorld, runtime: DemoRuntime, ids: [String: SessionID], checkouts: [String: URL]
    ) async throws {
        guard let session = ids[world.simulator.session], let checkout = checkouts[world.simulator.session] else { return }
        let app = try await DemoSimulator.buildApp(from: checkout, into: home.appending(path: "build"), world: world)
        let device = try await DemoSimulator.create(name: "\(world.simulator.project) (demo)", app: app, bundleID: world.simulator.bundleID)
        runtime.simulator = device
        try await withClient { client in
            let open = SimulatorOpenTabParams(sessionID: session, udid: device.udid, region: .side)
            if case .failure(let error) = try await client.request(.simulatorOpenTab(open)) { throw error }
        }
    }
}
