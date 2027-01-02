import Darwin
import Foundation
import PercolatorClient
import PercolatorProtocol

public enum FixtureError: Error, Equatable, CustomStringConvertible {
    case daemonExited(log: String)
    case daemonDidNotStart(lastError: String)
    case listenerFailed(String)
    case git(String)
    case unexpectedResponse(String)
    /// The fixture was stopped: it never starts again.
    case stopped

    public var description: String {
        switch self {
        case .stopped: "the fixture was stopped"
        case .daemonExited(let log): "percolatord exited during startup:\n\(log)"
        case .daemonDidNotStart(let lastError): "percolatord did not accept connections in time (last error: \(lastError))"
        case .listenerFailed(let reason): "the remote listener did not bind: \(reason)"
        case .git(let output): "git failed: \(output)"
        case .unexpectedResponse(let what): "unexpected daemon answer to \(what)"
        }
    }
}

/// One real `percolatord` for a UI test, in a throwaway home under `homeRoot` (never `~/.percolator-dev`), with remote
/// access on a loopback port the daemon picks (`start` returns it), a stub `claude`, host tools off and its own `xcslot`
/// store. The iOS lane's counterpart of the Mac UI tests' `TestDaemon`.
actor FixtureDaemon {
    let id: String
    let home: URL
    let hostID: String
    let binary: URL
    private var process: Process?
    /// `FixtureSpec.slotJob` (#708) once seeded; stopped with the daemon.
    private var slotJob: FixtureSlotJob?
    /// The remote port the daemon bound at its first start: a restart binds it again (paired apps dial it).
    private var boundRemotePort: UInt16?
    /// The person-only gate (`PERCOLATOR_PERSON_GATE`, DEBUG daemons only, #1141), set by `restartWithPersonGate`.
    private var personGate = false
    /// `stop` ran: nothing starts again (a gated restart under way when the test's teardown stops the fixture).
    private var stopped = false
    /// #1182: the daemon runs this Mac's real `simctl` and sim worker (the demo scene's simulator), never the fakes.
    private(set) var realSimulator = false
    func useRealSimulator() { realSimulator = true }
    /// #1213: the demo's daemon runs the catalog probes (`PERCOLATOR_CATALOG_PROBE` unset), so its providers' catalogs,
    /// plans and usage arrive the way real ones do. Every other fixture keeps them off.
    var catalogProbes = false
    /// `FixtureSpec.demoSidebar`, set before `start`.
    var demoSidebar = false
    func seedDemoSidebar() { demoSidebar = true }
    /// `FixtureSpec.queuedSession` once submitted.
    var queuedSession: SessionID?
    /// The demo scene's running parts (`DemoScene`), stopped with the daemon.
    var demo: DemoRuntime?

    /// Creates the home and its files; nothing runs until `start()`.
    init(binary: URL, homeRoot: URL) throws {
        let id = UUID().uuidString.prefix(8).lowercased()
        self.id = String(id)
        self.binary = binary
        // Unique per fixture: two daemons on one Mac would otherwise derive one HostID from the machine name.
        hostID = "ui-\(id)"
        // Short: the daemon's Unix socket lives here (paths < 104 bytes).
        home = homeRoot.appending(path: "pci-\(id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        do {
            try Self.writeFiles(into: home, hostID: hostID, simulatorBin: Self.simulatorBin(in: homeRoot))
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
    }

    /// The checked-in recorded fake (`FixtureSpec.fakeClaudeTurn`), run where it is.
    static let fakeClaude = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "fake-claude")
    /// The demo's checked-in fake `codex` app-server (#1213), run where it is.
    static let fakeCodex = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "fake-codex")

    var socket: URL { home.appending(path: "daemon.sock") }
    var log: URL { home.appending(path: "daemon.log") }

    // MARK: Files

    /// The fake simulator's scripts, shared by every fixture under `homeRoot` (`FixtureSimulator.writeShared`).
    static func simulatorBin(in homeRoot: URL) -> URL { homeRoot.appending(path: "fake-sim-bin", directoryHint: .isDirectory) }

    static func writeFiles(into home: URL, hostID: String, simulatorBin: URL) throws {
        let stub = home.appending(path: "claude-stub")
        try executable(#"#!/bin/sh\#n[ "$1" = auth ] && echo '{"loggedIn":true,"email":"ui@example.com"}'\#nexit 0\#n"#, at: stub)
        try executable(shellScript(program: nil), at: home.appending(path: "fake-shell"))
        try Data(configJSON(claude: stub.path).utf8).write(to: home.appending(path: "config.json"))
        try Data(#"{"id":"\#(hostID)"}"#.utf8).write(to: home.appending(path: "host.json"))
        // Readable = Full Disk Access granted, so the Mac's real TCC state never reaches a test.
        try Data().write(to: home.appending(path: "fda-probe"))
        // #1726: `https://git.test/acme/<name>` clones a fixture repo (`FixtureSpec.folders`), never anything over a network.
        // New projects (#368) have no git identity.
        try Data("[url \"file://\(home.path)/repos/\"]\n\tinsteadOf = https://git.test/acme/\n".utf8).write(to: home.appending(path: "clone.gitconfig"))
        _ = try FixtureSimulator.link(into: home, shared: FixtureSimulator.writeShared(into: simulatorBin))
        FileManager.default.createFile(atPath: home.appending(path: "daemon.log").path, contents: nil)
    }

    /// The terminals' shell: says READY, then echoes its input. As `program` (#1394, a `FixtureSpec.nameProblem`-checked
    /// name): `cat` under that name takes the script's place, and prints READY itself (output makes the daemon look).
    static func shellScript(program: String?) -> String {
        let run = program.map { "exec -a \($0) cat <(print -r -- READY) -" } ?? "print -r -- READY\nexec cat"
        return "#!/bin/zsh -f\nstty -echo\n\(run)\n"
    }

    static func executable(_ script: String, at url: URL) throws {
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// The global config: the stub `claude`, no real `codex`/`gh`/network and no low-space reclaim (as the Mac harness's
    /// `hostToolsOff`), remote access on loopback only. No port: the daemon binds one it picks
    /// (`PERCOLATOR_REMOTE_ANY_PORT`, `environment`).
    static func configJSON(claude: String) -> String {
        """
        {"claude":{"binaryPath":"\(claude)"},\
        "codex":{"binaryPath":"/nonexistent/percolator-ui-test-codex"},\
        "linkPreviews":{"generic":false,"ghBinaryPath":"/nonexistent/percolator-ui-test-gh"},\
        "disk":{"lowSpace":0},\
        "remote":{"enabled":true,"bind":["127.0.0.1"]}}
        """
    }

    /// The daemon's whole environment: the throwaway home for state and `HOME` (no dotfiles of the real person), the
    /// DEBUG knobs that keep startup quiet, a throwaway build/test queue.
    static func environment(home: URL, realSimulator: Bool = false) -> [String: String] {
        var environment = [
            "PERCOLATOR_HOME": home.path,
            "HOME": home.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
            "PERCOLATOR_TERMINAL_SHELL": home.appending(path: "fake-shell").path,
            "PERCOLATOR_CATALOG_PROBE": "0",
            "PERCOLATOR_AUTONAME": "0",
            "PERCOLATOR_SYSTEM_STATUS": "0",
            "PERCOLATOR_GIT_STATUS": "0",
            "PERCOLATOR_FULL_DISK_ACCESS_PROBE": home.appending(path: "fda-probe").path,
            "PERCOLATOR_CLONE_GIT_CONFIG": home.appending(path: "clone.gitconfig").path,
            "XCSLOT_HOME": home.appending(path: "xcslot", directoryHint: .isDirectory).path,
            "PERCOLATOR_SLOTS_PID_LIVENESS": "1",
            // The remote listener binds port 0 whatever port is configured (#780).
            "PERCOLATOR_REMOTE_ANY_PORT": "1",
            // #294: the fake simulator and its device frames, never this Mac's simctl or Xcode.
            "PERCOLATOR_SIMCTL": home.appending(path: "fake-simctl").path,
            "PERCOLATOR_SIM_WORKER": home.appending(path: "fake-sim-worker").path,
            "PERCOLATOR_DEVICE_CHROME_ROOT": FixtureSimulator.chromeRoot(in: home).path,
            "PERCOLATOR_DEVICE_TYPES_ROOT": FixtureSimulator.typesRoot(in: home).path,
        ]
        if realSimulator {
            for key in ["PERCOLATOR_SIMCTL", "PERCOLATOR_SIM_WORKER", "PERCOLATOR_DEVICE_CHROME_ROOT", "PERCOLATOR_DEVICE_TYPES_ROOT"] {
                environment[key] = nil
            }
        }
        return environment
    }

    // MARK: Lifecycle

    /// Runs the daemon and waits until it accepts a connection and its remote listener is bound; returns the bound port,
    /// read from `remote.status` `listening`. `PERCOLATOR_REMOTE_ANY_PORT` (#780): the daemon binds a port itself, so the
    /// harness never picks a "free" one for it to bind later (#777).
    @discardableResult
    func start(timeout: Duration) async throws -> UInt16 {
        guard !stopped else { throw FixtureError.stopped }
        let process = Process()
        process.executableURL = binary
        var environment = Self.environment(home: home, realSimulator: realSimulator)
        // A restart comes back on the port it bound before (`pinRemotePort`), never another one.
        if try pinRemotePort() { environment["PERCOLATOR_REMOTE_ANY_PORT"] = nil }
        if personGate { environment["PERCOLATOR_PERSON_GATE"] = "1" }
        if demoSidebar { environment["PERCOLATOR_DEMO_SIDEBAR"] = "1" }
        if catalogProbes { environment["PERCOLATOR_CATALOG_PROBE"] = nil }
        process.environment = environment
        // Its cwd is under the home root, so `reap-test-root.sh` also kills a daemon the harness couldn't stop.
        process.currentDirectoryURL = home
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        try output.seekToEnd()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        self.process = process

        let deadline = ContinuousClock.now + timeout
        var lastError = "none"
        while true {
            guard process.isRunning else { throw FixtureError.daemonExited(log: logText()) }
            do {
                let response = try await withClient { try await $0.request(.remoteStatus) }
                guard case let .remoteStatus(status) = response else { throw FixtureError.unexpectedResponse("remote.status") }
                if let port = Self.boundPort(in: status.listening) {
                    if boundRemotePort == nil { boundRemotePort = port }
                    return port
                }
                if let failure = status.failure ?? status.bindFailures?.values.first { throw FixtureError.listenerFailed(failure) }
                lastError = "remote listener not bound yet"
            } catch let error as FixtureError {
                throw error
            } catch {
                lastError = String(describing: error)
            }
            guard ContinuousClock.now < deadline else { throw FixtureError.daemonDidNotStart(lastError: lastError) }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Writes the port bound at the first start into the config's `remote.port`; false before any start.
    private func pinRemotePort() throws -> Bool {
        guard let boundRemotePort else { return false }
        let file = home.appending(path: "config.json")
        guard var config = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              var remote = config["remote"] as? [String: Any] else { return false }
        remote["port"] = Int(boundRemotePort)
        config["remote"] = remote
        try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]).write(to: file, options: .atomic)
        return true
    }

    /// Stops the daemon (SIGTERM, SIGKILL after `grace`; the home stays) and starts it again with the person-only gate
    /// on, on the port it bound before. Pair before this: with the gate on, minting an invitation is person-only.
    func restartWithPersonGate(timeout: Duration, grace: Duration = .seconds(10)) async throws {
        await terminate(grace: grace)
        // A stop may have run while this one waited: never start again in its removed home.
        guard !stopped else { throw FixtureError.stopped }
        personGate = true
        let port = try await start(timeout: timeout)
        guard port == boundRemotePort else { throw FixtureError.listenerFailed("bound \(port), not the paired \(boundRemotePort ?? 0)") }
    }

    /// The port of the first `host:port` entry of `remote.status` `listening`.
    static func boundPort(in listening: [String]) -> UInt16? {
        guard let entry = listening.first, let colon = entry.lastIndex(of: ":") else { return nil }
        return UInt16(entry[entry.index(after: colon)...])
    }

    /// The spec's group projects (one root session each, grouped first), then a committed git repo registered as a project
    /// with a root session named after it, plus one worktree session per name after the first, then an invitation.
    func seed(_ spec: FixtureSpec, remotePort: UInt16) async throws -> FixtureInfo {
        // Read by the daemon at the agent's start: before any session is made.
        if spec.fakeClaudeTurn != nil {
            let claude = spec.fakeClaudeTurn != nil ? Self.fakeClaude.path : home.appending(path: "claude-stub").path
            try Self.fixtureConfig(claude: claude, spawnsChild: spec.child != nil).write(to: home.appending(path: "config.json"))
        }
        // Run by the daemon at each terminal's start.
        if let program = spec.terminalProgram {
            try Self.executable(Self.shellScript(program: program), at: home.appending(path: "fake-shell"))
        }
        var groupRepos: [URL] = []
        for name in spec.group?.projects ?? [] { groupRepos.append(try await makeRepo(name)) }
        var files = spec.fakeClaudeTurn == .fileLinks ? FixtureSpec.FakeTurn.fileLinksFiles : [:]
        if let config = spec.committedConfig { files[".percolator.json"] = Data(config.utf8) }
        let repo = try await makeRepo(spec.project, files: files)
        if spec.queuedSession != nil { try await addRemote(to: repo) }
        try Self.leaveChanged(spec.changedFiles, in: repo)
        for name in spec.folders {
            let folder = try await makeRepo(name)
            if let age = spec.usedFolders.firstIndex(of: name) { try leaveConversations(in: folder, hoursAgo: age + 1) }
        }
        if let panel = spec.panel { try Self.writePanel(panel, home: home) }
        return try await withClient { client in
            if let group = spec.group { try await self.addGroup(client, name: group.name, repos: groupRepos) }
            return try await self.populate(client, spec: spec, repo: repo, remotePort: remotePort)
        }
    }

    /// `paths` changed in `repo`'s working tree, uncommitted (#441): an existing file (README.md) gets lines appended, any
    /// other path is made with `FixtureSpec.changedFileLines` lines.
    static func leaveChanged(_ paths: [String], in repo: URL) throws {
        for path in paths {
            let file = repo.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let lines = (1 ... FixtureSpec.changedFileLines).map { "// Line \($0) of \(path), changed by the fixture." }
            try Data((existing + lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        }
    }

    /// Two made-up Claude Code conversations in `folder` (#1728), in the fixture's own account home: the person's stores are
    /// never read by a daemon whose home isn't the default one.
    private func leaveConversations(in folder: URL, hoursAgo: Int) throws {
        let slug = String(folder.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let store = home.appending(path: "accounts/claude/default/config/projects/\(slug)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        for hours in [hoursAgo, hoursAgo + 24] {
            let id = UUID().uuidString.lowercased()
            let line = try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": folder.path, "sessionId": id, "isSidechain": false])
            let file = store.appending(path: "\(id).jsonl")
            try (line + Data("\n".utf8)).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600 * Double(hours))], ofItemAtPath: file.path)
        }
    }

    /// A git repo named `name` with one commit: a README and `files` (repo-relative path -> bytes).
    private func makeRepo(_ name: String, files: [String: Data] = [:]) async throws -> URL {
        let repo = home.appending(path: "repos/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Data("# \(name)\n".utf8).write(to: repo.appending(path: "README.md"))
        for (path, data) in files {
            let url = repo.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try await git(["init", "-b", "main"], in: repo)
        try await git(["add", "."], in: repo)
        try await git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-m", "initial"], in: repo)
        return repo
    }

    /// Each repo added as a project, all in one sidebar group at the top.
    private func addGroup(_ client: DaemonClient, name: String, repos: [URL]) async throws {
        var projectIDs: [ProjectID] = []
        for repo in repos {
            let project = try await Self.addProject(client, at: repo)
            _ = try await addRootSession(client, to: project)
            projectIDs.append(project.id)
        }
        guard let host = projectIDs.first?.host else { return }
        let op = SidebarOp.createGroup(GroupID(host: host), name: name, index: 0, projectIDs: projectIDs)
        guard case .sidebarLayout = try await client.request(.sidebarApply(SidebarApplyParams(ops: [op]))) else {
            throw FixtureError.unexpectedResponse("sidebar.apply")
        }
    }

    /// Adds `repo`, named as its folder whatever the daemon reads from its files (#902): specs and tests go by that name.
    static func addProject(_ client: DaemonClient, at repo: URL) async throws -> Project {
        let name = repo.lastPathComponent
        guard case let .project(added) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))),
              case let .project(project) = try await client.request(.projectRename(ProjectRenameParams(projectID: added.id, name: name))) else {
            throw FixtureError.unexpectedResponse("project.add \(name)")
        }
        return project
    }

    /// A root session of `project` named after it.
    private func addRootSession(_ client: DaemonClient, to project: Project) async throws -> Session {
        let params = SessionCreateParams(projectID: project.id, name: project.name, workspace: .root)
        guard case let .sessionCreated(created) = try await client.request(.sessionCreate(params)) else {
            throw FixtureError.unexpectedResponse("session.create \(project.name)")
        }
        return created.session
    }

    /// Runs `body` on a fresh local connection, closed however `body` ends.
    func withClient<T: Sendable>(_ body: (DaemonClient) async throws -> T) async throws -> T {
        let (client, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        do {
            let result = try await body(client)
            await client.close()
            return result
        } catch {
            await client.close()
            throw error
        }
    }

    private func populate(_ client: DaemonClient, spec: FixtureSpec, repo: URL, remotePort: UInt16) async throws -> FixtureInfo {
        let project = try await Self.addProject(client, at: repo)
        // `project.add` makes no session (#893): the first one is a root session named after the project, as the
        // daemon's project home used to be, so a test's fixture looks the same.
        let root = try await addRootSession(client, to: project)
        var sessions: [FixtureInfo.SessionInfo] = [.init(id: root.id.description, name: root.name)]
        if let turn = spec.fakeClaudeTurn { try await runTurn(turn, prompt: spec.prompt(inSession: root.name), client, in: root) }
        if let panel = spec.panel { try await Self.openPanel(panel, in: root.id, client) }
        if let command = spec.failedSetup { try await failSetups(running: command, of: project.id, client) }
        for (index, name) in spec.sessions.dropFirst().enumerated() {
            let params = SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
            guard case let .sessionCreated(created) = try await client.request(.sessionCreate(params)) else {
                throw FixtureError.unexpectedResponse("session.create \(name)")
            }
            sessions.append(.init(id: created.session.id.description, name: created.session.name))
            if index == 0, spec.failedSetup != nil { try await waitForFailedSetup(of: project.id, program: spec.terminalProgram) }
            if spec.archived.contains(name) {
                let archive = SessionArchiveParams(sessionID: created.session.id, removeWorktree: false, force: true)
                guard case .session = try await client.request(.sessionArchive(archive)) else {
                    throw FixtureError.unexpectedResponse("session.archive \(name)")
                }
            } else if spec.turnInEverySession, let turn = spec.fakeClaudeTurn {
                try await runTurn(turn, prompt: spec.prompt(inSession: name), client, in: created.session)
            }
            if spec.queuedSession == name {
                if !spec.turnInEverySession, let turn = spec.fakeClaudeTurn { try await runTurn(turn, prompt: nil, client, in: created.session) }
                try await commitAndSubmit(created.session)
            }
        }
        if let child = spec.child {
            let spawned = try await spawnChild(child, of: root.id)
            sessions.append(.init(id: spawned.description, name: child.name))
        }
        if let ask = spec.projectRequest {
            try await requestProject(ask, in: root.id, repos: repo.deletingLastPathComponent())
        }
        if let job = spec.slotJob {
            let slotHome = home.appending(path: "xcslot", directoryHint: .isDirectory)
            // The root session's checkout is the project's repo: the daemon maps the job to it.
            slotJob = try FixtureSlotJob.start(
                slotHome: slotHome, worktree: repo.path, project: spec.project, label: job.label, lines: job.lines)
        }
        let invitation: Invitation
        switch try await client.request(.invitationCreate) {
        case .invitation(let created): invitation = created
        case .failure(let error): throw error
        default: throw FixtureError.unexpectedResponse("invitation.create")
        }
        return FixtureInfo(
            id: id, link: invitation.link, hostID: hostID, project: spec.project, sessions: sessions, remotePort: remotePort,
            slotJobID: slotJob?.id, workspaceID: project.workspaceSessionID?.description)
    }

    /// #1731: `command` becomes the project's setup, and every terminal's shell fails from now on.
    private func failSetups(running command: String, of project: ProjectID, _ client: DaemonClient) async throws {
        try Self.executable("#!/bin/zsh -f\nexit \(FixtureSpec.failedSetupExitCode)\n", at: home.appending(path: "fake-shell"))
        let params = UpdateProjectSettingParams(projectID: project, key: .setupCommand, user: .set(.string(command)))
        guard case .project = try await client.request(.projectUpdateSetting(params)) else {
            throw FixtureError.unexpectedResponse("project.updateSetting")
        }
    }

    /// Until the daemon says `project`'s setup failed; then terminals work as before.
    private func waitForFailedSetup(of project: ProjectID, program: String?, timeout: Duration = .seconds(20)) async throws {
        let deadline = ContinuousClock.now + timeout
        while true {
            let (client, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
            await client.close()
            if welcome.snapshot.projects.first(where: { $0.id == project })?.setup?.failure != nil { break }
            guard ContinuousClock.now < deadline else { throw FixtureError.unexpectedResponse("the failing setup: no failure reported") }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Self.executable(Self.shellScript(program: program), at: home.appending(path: "fake-shell"))
    }

    /// Sends `prompt` (naming `turn`: `FixtureSpec.prompt(inSession:)`) to the session's agent and waits for the turn to
    /// finish (a question: to ask).
    private func runTurn(
        _ turn: FixtureSpec.FakeTurn, prompt: String?, _ client: DaemonClient, in session: Session
    ) async throws {
        guard let agent = session.agents.first else { throw FixtureError.unexpectedResponse("session.create: no agent") }
        // Subscribed first: the turn can't finish unseen.
        let events = try await client.subscribe(agent: agent.id).events
        try await client.prompt(prompt ?? turn.prompt, to: agent.id)
        for await event in events {
            switch event.event {
            case .turnCompleted: return
            case .permissionRequested where turn == .question || turn == .approval: return
            case .processExited(let exit): throw FixtureError.unexpectedResponse("the fake claude exited: \(exit)")
            default: continue
            }
        }
        try Task.checkCancellation()
        throw FixtureError.unexpectedResponse("the agent's stream ended before its turn did")
    }

    /// SIGTERM, SIGKILL after `grace`, then the home is removed. Safe to repeat.
    func stop(grace: Duration = .seconds(10)) async {
        stopped = true
        // Taken first: a second stop meanwhile (actor reentrancy) finds none to tear down again.
        let runtime = demo
        demo = nil
        await runtime?.stop()
        if let slotJob {
            slotJob.stop()
            // Reaped before the home goes (a zombie still answers `kill(pid, 0)`).
            _ = await Self.waitForExit(slotJob.owner, timeout: grace)
        }
        slotJob = nil
        await terminate(grace: grace)
        await OffPool.perform { [home] in try? FileManager.default.removeItem(at: home) }
    }

    /// SIGTERM, SIGKILL after `grace`; the home stays.
    private func terminate(grace: Duration) async {
        if let process, process.isRunning {
            process.terminate()
            if !(await Self.waitForExit(process, timeout: grace)) {
                kill(process.processIdentifier, SIGKILL)
                _ = await Self.waitForExit(process, timeout: grace)
            }
        }
        process = nil
    }

    /// The spec's queued job's owner (`FixtureSpec.slotJob`) while the fixture runs.
    var slotOwnerPID: Int32? { slotJob.map(\.owner.processIdentifier) }

    var isRunning: Bool { process?.isRunning ?? false }
    var processIdentifier: Int32? { process?.processIdentifier }

    func logText() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }

    /// Polls (cancellable) until `process` is gone.
    static func waitForExit(_ process: Process, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if !process.isRunning { return true }
            if kill(process.processIdentifier, 0) == -1, errno == ESRCH { return true }
            guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { break }
        }
        return !process.isRunning
    }

    func git(_ arguments: [String], in directory: URL) async throws {
        let result = try await OffPool.run { () throws -> (Int32, String) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.environment = ["HOME": directory.path, "PATH": "/usr/bin:/bin"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: output, as: UTF8.self))
        }
        guard result.0 == 0 else { throw FixtureError.git(result.1) }
    }
}

/// Blocking file and process work on a thread of its own, never the cooperative pool.
enum OffPool {
    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread { continuation.resume(with: Result { try work() }) }
        }
    }

    static func perform(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                work()
                continuation.resume()
            }
        }
    }
}
