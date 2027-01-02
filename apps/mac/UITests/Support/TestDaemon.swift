import Darwin
import Foundation
import ImageIO
import PercolatorClient
import PercolatorProtocol
import UniformTypeIdentifiers

enum HarnessError: Error, CustomStringConvertible {
    case missingDaemonBinary
    case daemonExited(log: String)
    case daemonDidNotStart(lastError: String, log: String)
    case git(String)
    case alreadyStarted
    case timedOut(String)
    case noRootSession(String)
    case listenerFailed(String)
    case stateDatabase(String)

    var description: String {
        switch self {
        case .missingDaemonBinary: "PERCOLATORD_BINARY is not set or not executable (run through the Percolator scheme)"
        case .daemonExited(let log): "percolatord exited during startup:\n\(log)"
        case .daemonDidNotStart(let lastError, let log): "percolatord did not accept connections in time (last error: \(lastError)):\n\(log)"
        case .git(let message): "git failed: \(message)"
        case .alreadyStarted: "TestDaemon.start() called while the daemon is already running"
        case .timedOut(let what): "timed out waiting for \(what)"
        case .noRootSession(let project): "the seeded root session of \(project) is missing"
        case .listenerFailed(let what): "\(what) failed to listen"
        case .stateDatabase(let sql): "sqlite3 failed on the daemon database: \(sql.prefix(120))"
        }
    }
}

/// A real `percolatord` in a throwaway `PERCOLATOR_HOME`, with a scripted shell, for UI tests. Short paths on purpose:
/// Unix socket paths are limited to 103 bytes. The daemon is always started with an explicit `PERCOLATOR_HOME`, so a
/// test can never touch `~/.percolator-dev`.
///
/// With `remote: .on`, the daemon's remote listener is on (loopback only, `<home>/config.json`), so the app can add it
/// as a remote host (`remoteURL`) or a harness device (`requestPairing`) can pair with it. The config names no port and
/// the daemon runs with `PERCOLATOR_REMOTE_ANY_PORT=1` (DEBUG, #780): it binds a port itself whatever is configured and
/// `remoteStatus()` reads it back (`remotePort`); the harness never picks a "free" port for the daemon to bind later
/// (#777). `remote.status.port` is the configured (default) port, never the bound one.
///
/// `@unchecked Sendable`: a test drives it from one task at a time; teardown blocks capture it.
final class TestDaemon: @unchecked Sendable {
    struct Seed {
        let project: Project
        /// A root session named after the project (`project.add` makes none, #893); also `sessions[0]`.
        let root: Session
        /// The root session, then one new worktree per name after the first.
        let sessions: [Session]
        let repo: URL
    }

    let home: URL
    var socket: URL { home.appending(path: "daemon.sock") }
    /// How remote access starts.
    enum RemoteAccess {
        /// No `remote` config.
        case none
        /// On, bound to `127.0.0.1` on a port the daemon picks.
        case on
        /// Off, with no bind: Settings > Remote turns it on at a real address, again on a port the daemon picks
        /// (read it from `remoteStatus().listening`, never `.port`).
        case off
    }

    /// The remote listener's loopback port as the last `remoteStatus()` saw it bound (every `waitUntilListening` and
    /// `waitForRemoteStatus` reads one); nil until then. A listener bound again on port 0 (remote access toggled, bind
    /// changed) gets another port: read the status again before using this.
    private(set) var remotePort: UInt16?
    /// Where the listener answers; only after `waitUntilListening` (port 0 before: connects nowhere).
    var remoteURL: URL { URL(string: "ws://127.0.0.1:\(remotePort ?? 0)")! }
    /// The protocol the daemon speaks and reports instead of the real one (`PERCOLATOR_PROTOCOL_VERSION_OVERRIDE`, DEBUG
    /// daemons only), to stand in for an older or newer daemon than the app.
    let protocolVersion: Int?
    /// Whether the daemon names prompt-first sessions with a `claude -p` one-shot (`PERCOLATOR_AUTONAME`, DEBUG daemons
    /// only). Off unless a suite asks: every other suite's daemon then never starts an extra `claude` for naming.
    let autoName: Bool
    /// Whether the daemon reads the System accounts' sign-in state at startup (`PERCOLATOR_SYSTEM_STATUS`, DEBUG daemons
    /// only): the stub `claude` then answers `auth status --json` as signed in as `ui@example.com`. Off unless a suite asks.
    let systemStatus: Bool
    /// Whether the daemon computes `Session.git` (`PERCOLATOR_GIT_STATUS`, DEBUG daemons only). Off unless a suite shows
    /// git summaries: every other suite's daemon then starts no FSEvents watcher or `git status` per session.
    let gitStatus: Bool
    /// Whether the daemon seeds the sample sidebar (`PERCOLATOR_DEMO_SIDEBAR`, `DemoSidebarSeed`, DEBUG daemons only).
    let demoSidebar: Bool
    /// Whether the person-only gate is on without a rendezvous (`PERCOLATOR_PERSON_GATE`, DEBUG daemons only, #492): no
    /// local client is the person, a paired device (the app adding this daemon as a remote host) is.
    private(set) var personGate = false
    /// Extra provider ids the daemon registers (`PERCOLATOR_TEST_PROVIDERS`, DEBUG daemons only): each is Claude under
    /// another id (`TestAliasProvider`, "Codex"-shaped capabilities), launched through the same stub `claude`.
    let extraProviders: [String]
    /// The file the daemon probes for Full Disk Access instead of TCC.db (DEBUG `PERCOLATOR_FULL_DISK_ACCESS_PROBE`):
    /// readable = granted. Default granted, so this Mac's real TCC state never reaches a UI test.
    let fullDiskAccessProbe: URL
    /// The scripted `simctl` and worker (`FakeSimulator`) the daemon runs instead of the real ones (DEBUG
    /// `PERCOLATOR_SIMCTL` / `PERCOLATOR_SIM_WORKER`); nil unless `simulators: true`.
    let fakeSimulator: (simctl: URL, worker: URL)?
    /// Every page the browser host asks for off this Mac fails (`PERCOLATOR_BROWSER_HOST_EXTRA_ARGS`, DEBUG): its proxy is
    /// a port nothing listens on. A tab `openBrowser` made on a real site's address keeps it (one typed never commits).
    private(set) var browserOffline = false
    private let binary: URL
    private let shell: URL
    private let log: URL
    private var process: Process?
    private var logHandle: FileHandle?
    /// The `xcslot` store the daemon watches (`XCSLOT_HOME`; tickets under `<slotHome>/v1`). Liveness is "pid alive"
    /// there (`PERCOLATOR_SLOTS_PID_LIVENESS=1`, DEBUG daemons only): `enqueueSlot` writes tickets without holding locks (it creates the pool `.lock` file: a pool without one reads empty).
    var slotHome: URL { home.appending(path: "xcslot", directoryHint: .isDirectory) }
    /// The `/bin/sleep` owners `enqueueSlot` spawned; killed by `stop()`.
    private var slotOwners: [Process] = []

    /// `hostID` is written to `<home>/host.json` before the first start: two harness daemons on one Mac would otherwise
    /// derive the same `HostID` from the machine name (the app flags that as a host-id conflict).
    ///
    /// `extraProviders` registers those ids as second providers (see the property).
    ///
    /// `autoName` leaves the daemon's session naming on (`NewSessionUITests`); off by default (`PERCOLATOR_AUTONAME=0`).
    ///
    /// `simulators` runs the daemon against `FakeSimulator`'s scripted `simctl` and worker (written into the home).
    init(
        remote access: RemoteAccess = .none, hostID: String? = nil, protocolVersion: Int? = nil,
        autoName: Bool = false, extraProviders: [String] = [], systemStatus: Bool = false,
        gitStatus: Bool = false, fullDiskAccess: Bool = true, simulators: Bool = false, demoSidebar: Bool = false,
        browserOffline: Bool = false
    ) throws {
        guard let path = ProcessInfo.processInfo.environment["PERCOLATORD_BINARY"],
              FileManager.default.isExecutableFile(atPath: path) else { throw HarnessError.missingDaemonBinary }
        self.protocolVersion = protocolVersion
        self.autoName = autoName
        self.systemStatus = systemStatus
        self.gitStatus = gitStatus
        self.demoSidebar = demoSidebar
        self.browserOffline = browserOffline
        self.extraProviders = extraProviders
        binary = URL(fileURLWithPath: path)
        home = URL(fileURLWithPath: "/tmp/pct-\(UUID().uuidString.prefix(6).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        fullDiskAccessProbe = home.appending(path: "fda-probe")
        do {
            FileManager.default.createFile(atPath: fullDiskAccessProbe.path, contents: Data())
            try FileManager.default.setAttributes(
                [.posixPermissions: fullDiskAccess ? 0o644 : 0o000], ofItemAtPath: fullDiskAccessProbe.path
            )
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
        do {
            fakeSimulator = simulators ? try FakeSimulator.write(into: home) : nil
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
        shell = home.appending(path: "fake-shell")
        log = home.appending(path: "daemon.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        try "#!/bin/zsh -f\nstty -echo\nprint -r -- READY\nexec cat\n".write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
        // A `claude` the daemon resolves, so `session.create` isn't refused `providerUnavailable` on a machine (the VM)
        // with none. It goes in `config.json` (`claude.binaryPath`, global-only): the daemon finds binaries through its
        // login-shell environment, never this process's PATH. A suite's fake claude replaces the whole file
        // (`writeConfig(binary:)` and the like name their own `binaryPath`); nothing is meant to run this one.
        let stub = home.appending(path: "claude-stub")
        let signedIn = #"{"loggedIn":true,"email":"ui@example.com"}"#
        try "#!/bin/sh\n[ \"$1\" = auth ] && echo '\(signedIn)'\nexit 0\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let claude = #""claude":{"binaryPath":"\#(stub.path)"}"#
        let remote = switch access {
        case .none: ""
        case .on: #","remote":{"enabled":true,"bind":["127.0.0.1"]}"#
        case .off: #","remote":{"enabled":false}"#
        }
        try "{\(claude)\(Self.hostToolsOff)\(remote)}".write(to: home.appending(path: "config.json"), atomically: true, encoding: .utf8)
        if let hostID {
            try #"{"id":"\#(hostID)"}"#.write(to: home.appending(path: "host.json"), atomically: true, encoding: .utf8)
        }
    }

    /// Grants or revokes Full Disk Access as the daemon sees it; read again on the next hello or `host.checkAccess`.
    func setFullDiskAccess(_ granted: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: granted ? 0o644 : 0o000], ofItemAtPath: fullDiskAccessProbe.path
        )
    }

    /// The host-tool config every harness `config.json` carries (after its `claude` entry), so no UI test runs the host's
    /// real tools or reaches the network: `codex.binaryPath` doesn't exist (Codex shows unavailable); link previews have
    /// generic pages off and `linkPreviews.ghBinaryPath` names a missing `gh` (every link shows "No preview" unless a
    /// suite writes its own config with a fake `gh`). Also turns the low-space reclaim off (`lowSpaceOff`).
    static let hostToolsOff = codexOff + "," + linkPreviewsConfig(gh: "/nonexistent/percolator-ui-test-gh") + lowSpaceOff

    /// The `disk` config fragment (leading comma included): on a VM disk below the default threshold an archive would
    /// trash its free worktree right away, racing any test that expects one.
    private static let lowSpaceOff = #","disk":{"lowSpace":0}"#

    /// The naming config (leading comma included) for a daemon with `autoName`: the default `["apple","cheapest"]` would try
    /// the host's real on-device model first; `cheapest` alone goes to the session's (fake) provider.
    static let namingOnProvider = #","sessions":{"autoName":{"model":"cheapest"}}"#

    /// The `codex` config fragment (leading comma included): a missing binary.
    static let codexOff = #","codex":{"binaryPath":"/nonexistent/percolator-ui-test-codex"}"#

    /// The `linkPreviews` fragment (no leading comma): generic pages off, `ghBinaryPath` = `gh`.
    static func linkPreviewsConfig(gh: String) -> String {
        #""linkPreviews":{"generic":false,"ghBinaryPath":"\#(gh)"}"#
    }

    /// The fake simctl's stored `key` for `udid` (`<home>/fake-sim/<udid>.<key>`, trimmed); nil while never written.
    func fakeSimulatorValue(_ udid: String, _ key: String) throws -> String? {
        let url = FakeSimulator.stateDirectory(in: home).appending(path: "\(udid).\(key)")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Powers `udid` off behind the daemon's back, as Xcode would.
    func shutDownFakeSimulator(_ udid: String) throws {
        let url = FakeSimulator.stateDirectory(in: home).appending(path: "\(udid).state")
        try Data("Shutdown\n".utf8).write(to: url)
    }

    /// Makes the fake worker for `udid` advertise `framebuffer` (and answer `ringStart` with a nonexistent ring), so the
    /// simulator surface mounts its input layer. Call before the device attaches.
    func enableFakeFramebuffer(_ udid: String) throws {
        let url = FakeSimulator.stateDirectory(in: home).appending(path: "\(udid).framebuffer")
        try Data().write(to: url)
    }

    /// `udid`'s worker offers a pointer, as an iPad's does (before the attach).
    func enableFakePointer(_ udid: String) throws {
        try Data().write(to: FakeSimulator.stateDirectory(in: home).appending(path: "\(udid).pointer-on"))
    }

    /// Writes `udid` into `xcslot`'s `sims.json` as `worktree`'s own simulator, as `xcslot sim register` would (no
    /// `name`: the daemon's idle shutdown leaves it alone). Replaces the whole registry.
    func registerSimulator(_ udid: String, worktree: String) throws {
        guard let resolved = realpath(worktree, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(resolved) }
        let entry = [
            "udid": udid, "worktree": String(cString: resolved),
            "registeredAt": Date.now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
        ]
        let store = slotHome.appending(path: "v1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [entry]).write(to: store.appending(path: "sims.json"))
    }

    /// Makes `io … screenshot` for `udid` write an incompressible noise PNG larger than 8 MiB (2600x1400 RGBA, ~14 MB;
    /// generated once into `<home>/fake-sim/large.png`), so the daemon downscales it and offers the full capture (#312).
    func enableLargeScreenshot(udid: String) throws {
        let directory = FakeSimulator.stateDirectory(in: home)
        let large = directory.appending(path: "large.png")
        if !FileManager.default.fileExists(atPath: large.path) {
            let width = 2600, height = 1400
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            var generator = SystemRandomNumberGenerator()
            for index in stride(from: 0, to: pixels.count, by: 8) {
                withUnsafeBytes(of: generator.next()) { bytes in
                    for offset in 0..<8 { pixels[index + offset] = bytes[offset] }
                }
            }
            let data = Data(pixels) as CFData
            guard let provider = CGDataProvider(data: data),
                  let image = CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let destination = CGImageDestinationCreateWithURL(large as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        }
        try Data().write(to: directory.appending(path: "\(udid).largeshot"))
    }

    func logText() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }

    /// Replaces the scripted terminal shell (`PERCOLATOR_TERMINAL_SHELL`) for terminals opened from now on: the daemon
    /// runs the file at each spawn. `script` is the zsh body after `#!/bin/zsh -f` (`BrowserTabTests`' dev server).
    func scriptTerminalShell(_ script: String) throws {
        try "#!/bin/zsh -f\n\(script)\n".write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
    }

    /// Starts the daemon again (after `kill`) with the person-only gate on (`personGate`); pair before this (pairing
    /// approval is itself person-only).
    func startWithPersonGate() async throws {
        personGate = true
        try await start()
    }

    /// Starts the daemon (again, after `kill` or `stopForRestart`) and waits until it accepts a connection.
    func start() async throws {
        if let process, process.isRunning { throw HarnessError.alreadyStarted }
        let pinned = try pinRemotePort()
        try? logHandle?.close()
        let process = Process()
        process.executableURL = binary
        process.environment = [
            "PERCOLATOR_HOME": home.path,
            "PERCOLATOR_TERMINAL_SHELL": shell.path,
            // No startup `initialize` probe: a scripted claude's scenarios are for the test's own turns.
            "PERCOLATOR_CATALOG_PROBE": "0",
            // No naming one-shot either, unless the suite tests naming (`autoName`).
            "PERCOLATOR_AUTONAME": autoName ? "1" : "0",
            // Nor the System accounts' sign-in read, unless the suite shows it (`systemStatus`).
            "PERCOLATOR_SYSTEM_STATUS": systemStatus ? "1" : "0",
            // Nor the per-session git summary (watchers + git), unless the suite shows it (`gitStatus`).
            "PERCOLATOR_GIT_STATUS": gitStatus ? "1" : "0",
            // Nor the booted simulator inventory, unless on the fake `simctl`: never this Mac's devices.
            "PERCOLATOR_BOOTED_SIMULATORS": fakeSimulator == nil ? "0" : "1",
            // Full Disk Access reads this file's permissions, never the real TCC database.
            "PERCOLATOR_FULL_DISK_ACCESS_PROBE": fullDiskAccessProbe.path,
            // Clones read this git config instead of the person's, and never the network (`serveClones`).
            "PERCOLATOR_CLONE_GIT_CONFIG": home.appending(path: "clone.gitconfig").path,
            // The throwaway home too: the first terminal's login-shell capture then reads no dotfiles of the real user.
            "HOME": home.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
            // A throwaway build/test queue, never the Mac's real one: the home's own (the daemon sets it anyway, ADR 0030);
            // tickets written by the test count as live while their pid is (`enqueueSlot`).
            "XCSLOT_HOME": slotHome.path,
            "PERCOLATOR_SLOTS_PID_LIVENESS": "1",
        ]
        // The listener binds port 0 whatever port is configured (#780), except on a restart that must come back on the
        // port it bound before (`pinRemotePort`).
        if !pinned { process.environment?["PERCOLATOR_REMOTE_ANY_PORT"] = "1" }
        if !extraProviders.isEmpty { process.environment?["PERCOLATOR_TEST_PROVIDERS"] = extraProviders.joined(separator: ",") }
        if let protocolVersion { process.environment?["PERCOLATOR_PROTOCOL_VERSION_OVERRIDE"] = String(protocolVersion) }
        if demoSidebar { process.environment?["PERCOLATOR_DEMO_SIDEBAR"] = "1" }
        if browserOffline { process.environment?["PERCOLATOR_BROWSER_HOST_EXTRA_ARGS"] = "--proxy-server=127.0.0.1:1" }
        if personGate { process.environment?["PERCOLATOR_PERSON_GATE"] = "1" }
        if let fakeSimulator {
            process.environment?["PERCOLATOR_SIMCTL"] = fakeSimulator.simctl.path
            process.environment?["PERCOLATOR_SIM_WORKER"] = fakeSimulator.worker.path
            // Device frames (#351) from the fixture chrome, never this Mac's Xcode.
            process.environment?["PERCOLATOR_DEVICE_CHROME_ROOT"] = FakeSimulator.chromeRoot(in: home).path
            process.environment?["PERCOLATOR_DEVICE_TYPES_ROOT"] = FakeSimulator.typesRoot(in: home).path
        }
        let output = try FileHandle(forWritingTo: log)
        logHandle = output
        try output.seekToEnd()
        process.standardError = output
        process.standardOutput = output
        try process.run()
        self.process = process

        let deadline = Date().addingTimeInterval(20)
        var lastError = "none"
        while Date() < deadline {
            if !process.isRunning { throw HarnessError.daemonExited(log: logText()) }
            do {
                let (client, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
                await client.close()
                return
            } catch let error as ProtocolError where protocolVersion != nil && error.code == .versionMismatch {
                // The overridden daemon refuses a hello at the app's protocol, which is how it answers: it is up.
                return
            } catch {
                lastError = String(describing: error)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw HarnessError.daemonDidNotStart(lastError: lastError, log: logText())
    }

    /// Whether the app asked to replace the daemon: under `-UITesting` its replacer only writes this marker
    /// (`UITestDaemonReplacer`) instead of restarting anything.
    var replaceRequested: Bool {
        FileManager.default.fileExists(atPath: home.appending(path: "ui-test-replace-requested").path)
    }

    /// The first half of a clean restart, as the app's Restart asks for it (`daemon.shutdown`, `restart: true`): the
    /// daemon saves what it holds (its conversation log flushes at shutdown) and exits; clients take the ordinary
    /// reconnect path until `start` (a SIGTERM would announce a quit, which leaves the app stopped). Unlike `kill`, nothing
    /// written just before is lost. Keeps the home. A daemon still up after 20 s fails it.
    func stopForRestart() async throws {
        guard let process, process.isRunning else { throw HarnessError.daemonExited(log: logText()) }
        try await withConnection { client, _ in
            guard case .accepted = try await client.request(.daemonShutdown(DaemonShutdownParams(restart: true))) else {
                throw ClientError.unexpectedResponse
            }
        }
        guard Self.waitForExit(process, timeout: 20) else { throw HarnessError.timedOut("the daemon was still running 20 s after daemon.shutdown") }
        self.process = nil
    }

    /// SIGKILL: a crash, so nothing is cleaned up (the socket file stays behind).
    func kill() {
        guard let process, process.isRunning else { return }
        Foundation.kill(process.processIdentifier, SIGKILL)
        Self.waitForExit(process, timeout: 10)
        self.process = nil
    }

    /// Waits until `process` is gone, for at most `timeout` seconds; true when it is. Not `waitUntilExit()`: that
    /// waits for Foundation's termination notification on this thread's run loop, which can fail to arrive for a
    /// process that has already exited, and then blocks the whole test run forever (seen in the VM).
    @discardableResult
    static func waitForExit(_ process: Process, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !process.isRunning { return true }
            if Foundation.kill(process.processIdentifier, 0) == -1, errno == ESRCH { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return !process.isRunning
    }

    /// Stops the daemon cleanly and removes the throwaway home. A daemon that ignores SIGTERM for 10 s is killed: a
    /// teardown that waits forever would hang the whole run.
    func stop() {
        for owner in slotOwners where owner.isRunning {
            owner.terminate()
            Self.waitForExit(owner, timeout: 5)
        }
        slotOwners = []
        if let process, process.isRunning {
            process.terminate()
            if !Self.waitForExit(process, timeout: 10) {
                FileHandle.standardError.write(Data("TestDaemon.stop: percolatord ignored SIGTERM for 10 s, sending SIGKILL\n".utf8))
                Foundation.kill(process.processIdentifier, SIGKILL)
                Self.waitForExit(process, timeout: 10)
            }
        }
        process = nil
        try? logHandle?.close()
        logHandle = nil
        try? FileManager.default.removeItem(at: home)
    }

    func connect() async throws -> (DaemonClient, Welcome) {
        try await DaemonClient.connect(socketPath: socket, clientKind: .test)
    }

    /// Runs `body` on a fresh connection and closes it before returning, whether or not `body` throws.
    func withConnection<T>(_ body: (DaemonClient, Welcome) async throws -> T) async throws -> T {
        let (client, welcome) = try await connect()
        do {
            let result = try await body(client, welcome)
            await client.close()
            return result
        } catch {
            await client.close()
            throw error
        }
    }

    // MARK: Remote access

    /// The listener's status, asked over the local socket. Records the port it is bound on (`remotePort`).
    func remoteStatus() async throws -> RemoteStatus {
        let status = try await withConnection { client, _ in
            guard case let .remoteStatus(status) = try await client.request(.remoteStatus) else {
                throw ClientError.unexpectedResponse
            }
            return status
        }
        if let port = Self.boundPort(in: status.listening) { remotePort = port }
        return status
    }

    /// Waits until `condition` holds for the listener's status, and returns that status.
    @discardableResult
    func waitForRemoteStatus(
        _ what: String, timeout: Duration = .seconds(20), _ condition: @escaping @Sendable (RemoteStatus) -> Bool
    ) async throws -> RemoteStatus {
        try await poll(what, timeout: timeout) {
            let status = try await self.remoteStatus()
            return condition(status) ? status : nil
        }
    }

    /// Waits until the remote listener is bound (it binds after the local socket, and retries after a restart);
    /// `remotePort` is then the port it bound.
    func waitUntilListening(timeout: Duration = .seconds(20)) async throws {
        _ = try await poll("the remote listener", timeout: timeout) {
            Self.boundPort(in: try await self.remoteStatus().listening)
        }
    }

    /// The port of the first `host:port` entry of `remote.status` `listening`.
    static func boundPort(in listening: [String]) -> UInt16? {
        guard let entry = listening.first, let colon = entry.lastIndex(of: ":") else { return nil }
        return UInt16(entry[entry.index(after: colon)...])
    }

    /// A loopback port that refuses connections and that nothing in a test run can come to hold: below the ephemeral
    /// range (no `bind(0)` is ever given it) and binding it by number on `127.0.0.1` needs root. For "nothing listens
    /// there" URLs: never a port something just released, which a parallel `bind(0)` may own by then (#777).
    static let refusingPort: UInt16 = 1

    /// Before a restart: writes the port the listener bound last time into `config.json` (`remote.port`), so the daemon
    /// comes back where the app (or a device) already knows it, as a real daemon restarts on its configured port. The
    /// one place a port is bound again after its holder released it (`scripts/AGENTS.md` Ports): the daemon retries
    /// the bind with backoff. Nothing to do (false) on a first start, or when a suite replaced the config without
    /// `remote`; true = the daemon must bind the configured port, so `start` leaves `PERCOLATOR_REMOTE_ANY_PORT` unset.
    private func pinRemotePort() throws -> Bool {
        guard let remotePort else { return false }
        let file = home.appending(path: "config.json")
        guard var config = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              var remote = config["remote"] as? [String: Any] else { return false }
        remote["port"] = Int(remotePort)
        config["remote"] = remote
        try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]).write(to: file, options: .atomic)
        return true
    }

    /// Approves the next device that asks to pair (as the person on this Mac would), returning its request.
    @discardableResult
    func approveNextPairing(timeout: Duration = .seconds(20)) async throws -> PairingInfo {
        try await decideNextPairing(timeout: timeout) { .pairingApprove(id: $0) }
    }

    /// Denies the next device that asks to pair, returning its request.
    @discardableResult
    func denyNextPairing(timeout: Duration = .seconds(20)) async throws -> PairingInfo {
        try await decideNextPairing(timeout: timeout) { .pairingDeny(id: $0) }
    }

    func pairedDevices() async throws -> [Device] {
        try await withConnection { client, _ in
            guard case let .devices(devices) = try await client.request(.deviceList) else {
                throw ClientError.unexpectedResponse
            }
            return devices
        }
    }

    /// Opens an invitation (`invitation.create`, local only), as Settings > Remote > Pair a Device… would; its `link`
    /// is the `percolator-dev://pair?…` text. Replaces any invitation still open.
    func createInvitation() async throws -> Invitation {
        try await withConnection { client, _ in
            switch try await client.request(.invitationCreate) {
            case .invitation(let invitation): return invitation
            case .failure(let error): throw error
            default: throw ClientError.unexpectedResponse
            }
        }
    }

    /// Cancels the open invitation: a device presenting it afterwards is told `invitationInvalid`.
    func cancelInvitation(_ id: String) async throws {
        try await withConnection { client, _ in
            if case let .failure(error) = try await client.request(.invitationCancel(id: id)) { throw error }
        }
    }

    /// A harness device that pairs from `link` (its invitation, no prompt) and starts connecting.
    func redeemInvitation(_ link: PairingLink, deviceName: String) -> RemoteDevice {
        let device = RemoteDevice(link: link, name: deviceName)
        device.connect()
        return device
    }

    /// A harness device (a fresh identity of its own) that starts asking this daemon's remote listener to pair, as
    /// another Mac would.
    func requestPairing(deviceName: String) -> RemoteDevice {
        let device = RemoteDevice(url: remoteURL, name: deviceName)
        device.connect()
        return device
    }

    /// Polls `.remoteStatus` for the pending pairing, then decides it over a local connection.
    private func decideNextPairing(timeout: Duration, _ decision: (String) -> Request) async throws -> PairingInfo {
        let info = try await poll("a pending pairing", timeout: timeout) { try await self.remoteStatus().pendingPairing }
        try await withConnection { client, _ in
            if case let .failure(error) = try await client.request(decision(info.id)) { throw error }
        }
        return info
    }

    /// Calls `check` every 100 ms until it returns a value; throws `HarnessError.timedOut` after `timeout`.
    func poll<T>(_ what: String, timeout: Duration, _ check: () async throws -> T?) async throws -> T {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let value = try await check() { return value }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw HarnessError.timedOut(what)
    }

    /// A git repo with one commit, registered as a project, with a root session named after the project (`root`, also
    /// `sessions[0]`, whatever `names[0]` says; `project.add` makes none, #893); the rest of `names` are new worktrees.
    /// `project` is read back after the sessions are made, so it is current. `committedConfig` is written to a committed
    /// `.percolator.json` first. `committedFiles` (repo-relative path → text) go into the same first commit: a root
    /// session's diff counts commits made after it started, so files meant as unchanged must be committed here. `remotes`
    /// (name → URL) are added before the project, so it carries them (#1411).
    func seed(
        projectName: String = "demo", parent: String = "repos", sessions names: [String] = ["main"], committedConfig: String? = nil,
        committedFiles: [String: String] = [:], remotes: KeyValuePairs<String, String> = [:]
    ) async throws -> Seed {
        let repo = home.appending(path: "\(parent)/\(projectName)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-b", "main"], in: repo)
        try "# \(projectName)\n".write(to: repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        var files = ["README.md"]
        if let committedConfig {
            try committedConfig.write(to: repo.appending(path: ".percolator.json"), atomically: true, encoding: .utf8)
            files.append(".percolator.json")
        }
        for (path, text) in committedFiles.sorted(by: { $0.key < $1.key }) {
            let url = repo.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            files.append(path)
        }
        try git(["add"] + files, in: repo)
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-m", "initial"], in: repo)
        for (name, url) in remotes { try git(["remote", "add", name, url], in: repo) }

        let (added, rootID, worktrees) = try await withConnection { client, _ in
            // Named as its folder, which the tests go by, whatever the daemon reads from its files (#902).
            guard case let .project(added) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))),
                  case let .project(project) = try await client.request(
                      .projectRename(ProjectRenameParams(projectID: added.id, name: repo.lastPathComponent))) else {
                throw ClientError.unexpectedResponse
            }
            let rootParams = SessionCreateParams(projectID: project.id, name: project.name, workspace: .root)
            guard case let .sessionCreated(root) = try await client.request(.sessionCreate(rootParams)) else {
                throw ClientError.unexpectedResponse
            }
            var worktrees: [Session] = []
            for name in names.dropFirst() {
                let params = SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
                guard case let .sessionCreated(created) = try await client.request(.sessionCreate(params)), case let session = created.session else {
                    throw ClientError.unexpectedResponse
                }
                worktrees.append(session)
            }
            return (project, root.session.id, worktrees)
        }
        return try await withConnection { _, welcome in
            guard let project = welcome.snapshot.projects.first(where: { $0.id == added.id }),
                  let root = welcome.snapshot.sessions.first(where: { $0.id == rootID }) else {
                throw HarnessError.noRootSession(projectName)
            }
            return Seed(project: project, root: root, sessions: [root] + worktrees, repo: repo)
        }
    }

    /// A new-worktree session in `project` run by `provider` (nil: the project's default), created through a client.
    func createSession(in project: Project, name: String, provider: String? = nil) async throws -> Session {
        try await withConnection { client, _ in
            let params = SessionCreateParams(
                projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil), provider: provider.map { ProviderID($0) })
            guard case let .sessionCreated(created) = try await client.request(.sessionCreate(params)) else { throw ClientError.unexpectedResponse }
            return created.session
        }
    }

    /// Registers an account for `provider` (nil: Claude) through a client, returning its id.
    func createAccount(_ label: String, provider: String? = nil) async throws -> AccountID {
        try await withConnection { client, _ in
            guard case let .account(account) = try await client.request(.accountCreate(AccountCreateParams(label: label, provider: provider.map { ProviderID($0) }))) else {
                throw ClientError.unexpectedResponse
            }
            return account.id
        }
    }

    /// Sets `session`'s side region to `fraction` of the workspace through `layout.apply`, as a divider drag would (new
    /// layouts open it at `SessionLayout.defaultSideFraction`, half the window); throws the daemon's refusal.
    func setSideFraction(_ fraction: Double, of session: SessionID) async throws {
        try await withConnection { client, _ in
            if case let .failure(error) = try await client.request(.layoutApply(LayoutApplyParams(sessionID: session, op: .setFraction(.side, fraction)))) {
                throw error
            }
        }
    }

    /// Opens a browser tab on `url` in `session`, as a clicked link does.
    func openBrowser(_ url: String, in session: SessionID) async throws -> BrowserTabID {
        try await withConnection { client, _ in
            let answer = try await client.request(.browserOpen(BrowserOpenParams(sessionID: session, url: url)))
            guard case let .browserTab(id) = answer else { throw ClientError.unexpectedResponse }
            return id
        }
    }

    /// The daemon's current sessions, read from a fresh Welcome.
    func sessions() async throws -> [Session] {
        try await withConnection { _, welcome in welcome.snapshot.sessions }
    }

    /// The daemon's current projects (effective sidebar order), read from a fresh Welcome.
    func projects() async throws -> [Project] {
        try await withConnection { _, welcome in welcome.snapshot.projects }
    }

    /// The host's sidebar layout (#304), read from a fresh Welcome.
    func sidebar() async throws -> SidebarLayout {
        try await withConnection { _, welcome in welcome.snapshot.sidebar ?? .empty }
    }

    /// Sends `sidebar.apply` (#304) as a client would; throws the daemon's refusal.
    @discardableResult
    func applySidebar(_ ops: [SidebarOp]) async throws -> SidebarLayout {
        try await withConnection { client, _ in
            switch try await client.request(.sidebarApply(SidebarApplyParams(ops: ops))) {
            case .sidebarLayout(let layout): return layout
            case .failure(let error): throw error
            default: throw ClientError.unexpectedResponse
            }
        }
    }

    /// Creates group `name` holding `projects` at the end of the top level, returning its id.
    @discardableResult
    func createGroup(_ name: String, containing projects: [ProjectID]) async throws -> GroupID {
        let id = try await withConnection { _, welcome in GroupID(host: welcome.hostID, local: UUID().uuidString) }
        let index = try await sidebar().entries.count
        try await applySidebar([.createGroup(id, name: name, index: index, projectIDs: projects)])
        return id
    }

    /// Archives a session (`session.archive`, as the sidebar's Archive does: never removing the worktree, a pool slot is
    /// released). `blockingRestore` then checks its branch out in a worktree outside Percolator (`<repo>-held-<branch>`),
    /// so a restore can't check it out again and is refused `worktreeMissing` (#749).
    func archive(_ session: Session, blockingRestore repo: URL? = nil) async throws {
        try await withConnection { client, _ in
            // `keep` (#1268): a seeded parent's children are detached, as before the daemon asked.
            let params = SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true, children: .keep)
            switch try await client.request(.sessionArchive(params)) {
            case .session: return
            case .failure(let error): throw error
            default: throw ClientError.unexpectedResponse
            }
        }
        guard let repo, case let .worktree(_, branch?, _, _) = session.workspace else { return }
        // `-B`: the archive may be deleting the (merged) branch in the background; held either way.
        let held = repo.deletingLastPathComponent().appending(path: "\(repo.lastPathComponent)-held-\(branch)")
        try git(["worktree", "add", "-B", branch, held.path, "HEAD"], in: repo)
    }

    /// Asks the daemon to quit or restart (`daemon.shutdown`, as the menu bar helper does). A quit exits 0 and stays
    /// down (no launchd here either way): `start()` runs it again on the same home.
    func requestShutdown(restart: Bool) async throws {
        try await withConnection { client, _ in
            if case let .failure(error) = try await client.request(.daemonShutdown(DaemonShutdownParams(restart: restart))) {
                throw error
            }
        }
    }

    /// Asks the daemon to restart once its agents are idle (`daemon.shutdown` whenIdle, #494/#1248), holding new prompts
    /// meanwhile or not.
    func requestRestartWhenIdle(holdNewWork: Bool) async throws {
        try await withConnection { client, _ in
            let params = DaemonShutdownParams(restart: true, whenIdle: true, holdNewWork: holdNewWork)
            if case let .failure(error) = try await client.request(.daemonShutdown(params)) { throw error }
        }
    }

    /// The daemon's drain as a new connection's welcome reports it (nil: none).
    func drain() async throws -> DaemonDrain? {
        try await withConnection { _, welcome in welcome.snapshot.drain }
    }

    /// Whether the daemon process has exited within `timeout` seconds (a requested quit exits 0). Once it has, it is
    /// forgotten (as `kill` does), so `start()` never mistakes it for one still running.
    func waitUntilExited(timeout: TimeInterval = 20) -> Bool {
        guard let process else { return true }
        guard Self.waitForExit(process, timeout: timeout) else { return false }
        self.process = nil
        return true
    }

    /// A job `enqueueSlot` put in the queue.
    struct SlotTicket {
        /// The daemon's job id, `<pool>:<seq>`.
        let id: String
        let pid: Int32
        let process: Process
    }

    /// Puts a job in the daemon's build/test queue the way `xcslot` would: spawns a `/bin/sleep 600` owner and writes
    /// its v1 ticket (`pools/<pool>/tickets/<seq>-<pid>.json`, the next `seq`), already admitted (running) when
    /// `admitted`. The worktree is canonicalized (`realpath`) like the daemon's session roots. The ticket is
    /// written as JSON by hand: the UI test target can't import the Slots package (format: `Ticket.swift`).
    func enqueueSlot(
        pool: String = "xcode", weight: Int = 1, worktree: String, project: String = "demo", label: String,
        admitted: Bool
    ) throws -> SlotTicket {
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/bin/sleep")
        owner.arguments = ["600"]
        try owner.run()
        slotOwners.append(owner)
        let pid = owner.processIdentifier

        let poolDir = slotHome.appending(path: "v1/pools/\(pool)", directoryHint: .isDirectory)
        let tickets = poolDir.appending(path: "tickets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tickets, withIntermediateDirectories: true)
        // A pool without `.lock` reads empty (snapshots never create it), so make it as `enqueue` does.
        let lock = poolDir.appending(path: ".lock")
        if !FileManager.default.fileExists(atPath: lock.path) {
            _ = FileManager.default.createFile(atPath: lock.path, contents: nil)
        }
        let seqFile = poolDir.appending(path: "seq")
        let last = (try? String(contentsOf: seqFile, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let seq = last + 1
        try "\(seq)\n".write(to: seqFile, atomically: true, encoding: .utf8)

        let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let now = Date()
        var ticket: [String: Any] = [
            "formatVersion": 1, "seq": seq, "pid": Int(pid), "pool": pool, "weight": weight, "project": project,
            "worktree": Self.canonical(worktree), "label": label, "command": "xcodebuild \(label)",
            "enqueuedAt": now.addingTimeInterval(-60).formatted(stamp),
        ]
        if admitted { ticket["admittedAt"] = now.formatted(stamp) }
        let data = try JSONSerialization.data(withJSONObject: ticket, options: [.sortedKeys])
        try data.write(to: tickets.appending(path: "\(seq)-\(pid).json"), options: .atomic)
        return SlotTicket(id: "\(pool):\(seq)", pid: pid, process: owner)
    }

    /// `pools/<pool>/priority` as the daemon wrote it (`slots.prioritize`), nil before.
    func slotPriority(pool: String = "xcode") -> String? {
        try? String(contentsOf: slotHome.appending(path: "v1/pools/\(pool)/priority"), encoding: .utf8)
    }

    /// `path` with symlinks resolved (`/tmp` → `/private/tmp`), else as given.
    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Adds a local branch `name` at the repo's HEAD (not checked out anywhere), for the branch pickers and renames.
    func seedBranch(_ name: String, in repo: URL) throws {
        try git(["branch", name], in: repo)
    }

    /// A committed git repo at `<home>/<parent>/<name>` that isn't a project, for Add Project's browser.
    @discardableResult
    func makeRepository(named name: String, parent: String = "repos") throws -> URL {
        let repo = home.appending(path: "\(parent)/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-b", "main"], in: repo)
        try "# \(name)\n".write(to: repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        try git(["add", "README.md"], in: repo)
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-m", "initial"], in: repo)
        return repo
    }

    /// Made-up Claude Code conversations in `folder` (#1728), in this daemon's own account home; the last `hoursAgo`.
    func leaveConversations(_ count: Int = 1, in folder: URL, hoursAgo: Int) throws {
        let path = Self.canonical(folder.path)
        let slug = String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let store = home.appending(path: "accounts/claude/default/config/projects/\(slug)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        for index in 0 ..< count {
            let id = UUID().uuidString.lowercased()
            let line = try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": path, "sessionId": id, "isSidechain": false])
            let file = store.appending(path: "\(id).jsonl")
            try (line + Data("\n".utf8)).write(to: file)
            let date = Date(timeIntervalSinceNow: -3600 * Double(hoursAgo + 24 * index))
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
    }

    /// Clones of an address under a key of `remotes` come from its value instead: `repos` (where `makeRepository` puts them)
    /// as a `file://` URL, or a server of the test's. An address under no key must never be cloned: it would reach the network.
    func serveClones(_ remotes: [String: String]) throws {
        let config = remotes.map { "[url \"\($0.value)\"]\n\tinsteadOf = \($0.key)\n" }.joined()
        try config.write(to: home.appending(path: "clone.gitconfig"), atomically: true, encoding: .utf8)
    }

    /// Who git commits as in new projects (`project.create`); nobody unless called.
    func setGitIdentity() throws {
        try "[user]\n\tname = Test\n\temail = test@example.com\n".write(to: home.appending(path: "clone.gitconfig"), atomically: true, encoding: .utf8)
    }

    /// Runs `sqlite3` on the home's daemon database (`ProviderStateEditing`: the state rows); its output.
    func sqlite(_ sql: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-batch", "-noheader", home.appending(path: "daemon.sqlite").path, sql]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw HarnessError.stateDatabase(sql) }
        return String(decoding: data, as: UTF8.self)
    }

    /// Runs `git` in `directory` (a suite shaping its seeded repo: commits, ignores).
    func git(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw HarnessError.git(String(decoding: output, as: UTF8.self))
        }
    }
}
