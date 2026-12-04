import Darwin
import Foundation
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorCore

/// The production browser host launcher (#322) against a shell-script "host" and a listener the test binds itself.
@Suite(.timeLimit(.minutes(1)))
struct UnixSocketHostLauncherTests {
    /// `<tmp>/run/h.sock`, `<tmp>/profile`, `<tmp>/Fake.app` whose executable runs `body` after recording its pid,
    /// arguments, environment and cwd under `<tmp>/out` (`$OUT` in `body`).
    struct Rig {
        let temp: TempDir
        var app: URL { temp.url.appending(path: "Fake.app") }
        var executable: URL { app.appending(path: "Contents/MacOS/\(BrowserHostLocation.executableName)") }
        var runDirectory: URL { temp.url.appending(path: "run") }
        var socket: URL { runDirectory.appending(path: "h.sock") }
        var profile: URL { temp.url.appending(path: "profile") }
        var out: URL { temp.url.appending(path: "out") }
        var log: URL { temp.url.appending(path: "logs/browser-host.log") }

        /// One script for every rig (`FakeExecutable`, #460): `$OUT` is `<rig>/out`, found from its own path
        /// (`<rig>/Fake.app/Contents/MacOS/…`); `prelude` and `body` are sourced from `$OUT/prelude` and `$OUT/body`.
        static let script = """
            #!/bin/sh
            OUT="${0%/Fake.app/*}/out"
            echo "$@" > "$OUT/args"
            env > "$OUT/env"
            echo x >> "$OUT/spawns"
            TOKEN=
            { IFS= read -r TOKEN <&3; } 2>/dev/null
            printf '%s' "$TOKEN" > "$OUT/token"
            . "$OUT/prelude"
            echo $$ > "$OUT/pid"
            pwd > "$OUT/cwd"
            echo started
            . "$OUT/body"

            """

        /// `prelude` runs before the pid is written (a run that exits there is never "started" for `bindOnceStarted`).
        /// The token the launcher passed on fd 3 lands in `$OUT/token` (empty without fd 3), never exported.
        init(prelude: String = "", body: String = "exec sleep 30") throws {
            temp = try TempDir()
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try Data((prelude + "\n").utf8).write(to: out.appending(path: "prelude"))
            try Data((body + "\n").utf8).write(to: out.appending(path: "body"))
            try FakeExecutable.installSymlink(Self.script, at: executable)
        }

        /// Replaces the symlink to the shared master with this rig's own file (never run), for tests that change its mode,
        /// its mtime or copy the bundle (a copied symlink still points at the master).
        func ownExecutable() throws {
            try FakeExecutable.installOwn(Self.script, at: executable)
        }

        /// `peerCheck` defaults to `.anyPeer`: the rig's listener is this test process, never the spawned script.
        func launcher(timeout: Duration = .seconds(20), stuckWriteLimit: Duration = UnixSocketHostConnection.defaultStuckWriteLimit, extraHostArguments: [String] = [], now: @escaping @Sendable () -> ContinuousClock.Instant = TestNow().now, peerCheck: HostPeerCheck = .anyPeer) -> UnixSocketHostLauncher {
            UnixSocketHostLauncher(appURL: app, socketURL: socket, profileURL: profile, connectTimeout: timeout, logURL: log, stuckWriteLimit: stuckWriteLimit, extraHostArguments: extraHostArguments, now: now, peerCheck: peerCheck)
        }

        /// The fake host started directly (no launcher), as the launcher would.
        func process(outputHighWater: Int = ManagedProcess.defaultOutputHighWater) throws -> ManagedProcess {
            let configuration = ProcessConfiguration(
                executable: executable, arguments: [], environment: ["HOME": FileManager.default.homeDirectoryForCurrentUser.path],
                currentDirectory: URL(fileURLWithPath: "/"))
            return try ManagedProcess.launch(configuration, maxLineLength: HostLog.maxLineLength, outputHighWater: outputHighWater)
        }

        func text(_ name: String) -> String? {
            (try? String(contentsOf: out.appending(path: name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// The script's pid, once it has written it (nil only when the test's time limit cancels the wait).
        func pid() async -> pid_t? {
            guard await waitFor({ text("pid").flatMap { pid_t($0) } != nil }) else { return nil }
            return text("pid").flatMap { pid_t($0) }
        }

        /// A host that ignores SIGTERM: the trap goes in the PRELUDE, so it is installed before the pid is written and
        /// `pid()` (hence `withHost`) is its readiness. A trap in `body` runs after the pid: a TERM sent on `pid()` can
        /// land first and kill the host (#772, #775).
        static func ignoringTerm() throws -> Rig {
            try Rig(prelude: "trap '' TERM", body: "while [ ! -f \"$OUT/go\" ]; do sleep 0.05; done")
        }

        /// Binds the host's listener only once the script runs: the launcher has prepared the run dir and removed any
        /// stale socket before spawning, so it can no longer unlink the test's socket.
        func bindOnceStarted(after delay: Duration = .zero) async throws -> TestListener {
            guard await pid() != nil else { throw NotStarted() }
            try await Task.sleep(for: delay)
            return try await TestListener.bindEventually(socket.path)
        }

        struct NotStarted: Error {}

        func remove() { temp.remove() }
    }

    /// The launcher's deadline clock (`now` seam): frozen at its creation and moved only by `jump`, so a deadline
    /// passes when the test says so, never because a loaded machine was slow (#359). Every rig launcher uses one; sleeps
    /// stay real.
    final class TestNow: Sendable {
        private let base = ContinuousClock.now
        private let state = Mutex<(offset: Duration, reads: Int)>((.zero, 0))
        var now: @Sendable () -> ContinuousClock.Instant {
            { self.base + self.state.withLock { state in state.reads += 1; return state.offset } }
        }
        func jump(_ duration: Duration) { state.withLock { $0.offset += duration } }
        /// How often the clock was read: a deadline or a stall is on the clock only once the code under test read it, so a
        /// test waits for a read past this before its `jump` (a jump before it would move the start, not pass the limit).
        var reads: Int { state.withLock { $0.reads } }
    }

    static func spawnCount(_ rig: Rig) -> Int { rig.text("spawns")?.split(separator: "\n").count ?? 0 }

    struct Host {
        let connection: UnixSocketHostConnection
        let listener: TestListener
        let peer: TestPeer
    }

    /// How the test's end answers the launcher's `auth` line (always checked: op `auth`, the fd-3 token, an int id).
    enum AuthAnswer: Sendable {
        /// `{"id":N,"ok":true}` followed (same write) by `extra`.
        case accept(extra: Data = Data())
        /// Closes the connection without a word (the host's failed auth).
        case close
        /// This line instead of the ok reply; the connection stays open.
        case reply(String)
        /// Nothing at all; the connection stays open.
        case silent
    }

    struct BadAuthLine: Error, CustomStringConvertible {
        var description: String
    }

    /// Reads and checks the launcher's first line on `peer`, then answers it per `answer`.
    static func answerAuth(_ peer: TestPeer, rig: Rig, _ answer: AuthAnswer) async throws {
        let line = try #require(await peer.readLine(), "no auth line")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], Comment(rawValue: line))
        let token = rig.text("token") ?? ""
        guard json["op"] as? String == BrowserHostOp.auth, let id = json["id"] as? Int,
              (json["args"] as? [String: String]) == ["token": token], token.count == 64 else {
            throw BadAuthLine(description: "\(line) (fd-3 token \(token))")
        }
        switch answer {
        case let .accept(extra): peer.send(Data("{\"id\":\(id),\"ok\":true}\n".utf8) + extra)
        case .close: peer.close()
        case let .reply(reply): peer.send(Data((reply + "\n").utf8))
        case .silent: break
        }
    }

    /// `task.value`, or `CancellationError` as soon as the caller is cancelled (the time limit), even while a wait inside
    /// `task` doesn't observe it (`untilCancelled`).
    static func value<T: Sendable>(of task: Task<T, any Error>) async throws -> T {
        guard let value = try await untilCancelled(task) else { throw CancellationError() }
        return value
    }

    /// The test's end of one launch: binds once the script started, accepts, answers `auth`.
    static func serve(_ rig: Rig, after delay: Duration = .zero, auth: AuthAnswer = .accept()) -> Task<(TestListener, TestPeer), any Error> {
        Task {
            let listener = try await rig.bindOnceStarted(after: delay)
            guard let peer = await listener.accept() else {
                listener.close()
                throw Rig.NotStarted()
            }
            do {
                try await answerAuth(peer, rig: rig, auth)
            } catch {
                peer.close()
                listener.close()
                throw error
            }
            return (listener, peer)
        }
    }

    /// Launches `rig`'s host, binds, accepts and authenticates, runs `body`, then ALWAYS terminates the host, closes both
    /// ends and removes the rig (unless `removeRig` is false; also when `body` or a `#require` throws), so no fake host
    /// outlives a failing test.
    static func withHost(
        _ rig: Rig, launcher: UnixSocketHostLauncher? = nil, bindAfter delay: Duration = .zero, auth: AuthAnswer = .accept(),
        removeRig: Bool = true, _ body: (Host) async throws -> Void
    ) async throws {
        let serving = serve(rig, after: delay, auth: auth)
        let launcher = launcher ?? rig.launcher()
        let launching = Task { try await launcher.launch() }
        do {
            let launched = try await value(of: launching)
            let (listener, peer) = try await value(of: serving)
            try await body(Host(connection: try #require(launched as? UnixSocketHostConnection), listener: listener, peer: peer))
        } catch {
            await cleanUp(rig, serving, launching, removeRig: removeRig)
            throw error
        }
        await cleanUp(rig, serving, launching, removeRig: removeRig)
    }

    /// In its own task, never cancelled: after a time limit cancelled the test it still terminates a host whose launch
    /// returned late, closes both ends, and only then removes the rig. The test waits for it unless cancelled itself.
    private static func cleanUp(
        _ rig: Rig, _ serving: Task<(TestListener, TestPeer), any Error>, _ launching: Task<any BrowserHostConnection, any Error>,
        removeRig: Bool
    ) async {
        serving.cancel()
        let work = Task {
            if let connection = try? await launching.value { await connection.terminate(killAfter: .seconds(2)) }
            if let (listener, peer) = try? await serving.value {
                peer.close()
                listener.close()
            }
            if removeRig { rig.remove() }
        }
        await untilCancelled(work)
    }

    static func alive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0
    }

    /// Waits for `pid` to be gone (reaped by the launcher's process group).
    static func gone(_ pid: pid_t) async -> Bool {
        await eventually { !alive(pid) }
    }

    /// Bounded by the test's time limit, not wall time (`waitFor`).
    static func eventually(_ condition: () -> Bool) async -> Bool {
        await waitFor(condition)
    }

    static func expectUnavailable(_ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected BrowserHostError.unavailable")
        } catch let error as BrowserHostError {
            guard case .unavailable = error else {
                Issue.record("expected .unavailable, got \(error)")
                return
            }
        } catch {
            Issue.record("expected BrowserHostError.unavailable, got \(error)")
        }
    }

    /// Every line until `incoming` ends, or nil (recorded as an issue) when it hasn't ended within `timeout`.
    static func linesUntilEnd(of incoming: AsyncStream<Data>, within timeout: Duration = TestTiming.prompt) async -> [String]? {
        let lines = await withTaskGroup(of: [String]?.self) { group in
            group.addTask {
                var lines: [String] = []
                for await line in incoming { lines.append(String(decoding: line, as: UTF8.self)) }
                return lines
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if lines == nil { Issue.record("incoming did not end within \(timeout)") }
        return lines
    }

    // MARK: - Connect

    /// A host that never gets to run (#460: an exec held before dyld; here it stops itself first) fails its test at the
    /// time limit: the cancellation ends `withHost` at once, and the launch it abandons still kills the host.
    @Test func aHostThatNeverRunsEndsWithHostOnCancellation() async throws {
        let rig = try Rig(prelude: "echo $$ > \"$OUT/early\"; kill -STOP $$")
        defer { rig.remove() }
        let test = Task { try await Self.withHost(rig, removeRig: false) { _ in Issue.record("never connected") } }
        #expect(await Self.eventually { rig.text("early").flatMap { pid_t($0) } != nil })
        let stopped = try #require(rig.text("early").flatMap { pid_t($0) })
        test.cancel()
        await #expect(throws: CancellationError.self) { try await test.value } // before this test's own limit
        #expect(await Self.gone(stopped), "the abandoned launch killed it")
    }

    @Test func connectsWhenTheSocketAppearsLateAndPassesArgumentsEnvironmentAndDirectory() async throws {
        let rig = try Rig(body: "echo to-stderr >&2\nexec sleep 30")
        try await Self.withHost(rig, bindAfter: .milliseconds(300)) { host in
            let pid = try #require(await rig.pid())
            #expect(rig.text("args") == "--socket \(rig.socket.path) --profile \(rig.profile.path) --token-fd 3")
            #expect(rig.text("cwd") == "/")
            let env = rig.text("env") ?? ""
            #expect(env.contains("HOME=\(FileManager.default.homeDirectoryForCurrentUser.path)"))
            #expect(!env.contains("PATH=/"))
            #expect(!env.contains("PERCOLATOR"))

            var mode = stat()
            #expect(lstat(rig.runDirectory.path, &mode) == 0)
            #expect(mode.st_mode & 0o777 == 0o700)
            #expect(mode.st_mode & S_IFMT == S_IFDIR)
            #expect(lstat(rig.profile.path, &mode) == 0)
            #expect(mode.st_mode & 0o777 == 0o700)

            try await host.connection.write(Data("{\"id\":\"1\"}\n".utf8))
            #expect(await host.peer.readLine() == "{\"id\":\"1\"}")

            await host.connection.terminate(killAfter: .seconds(5))
            #expect(await Self.gone(pid))
            // stdout, then the exit and the stderr tail, went to the log.
            await untilCancelled { [connection = host.connection] in await connection.logFlushed() }
            let log = try String(contentsOf: rig.log, encoding: .utf8)
            #expect(log.contains("started\n"))
            #expect(log.contains("[browser host \(pid) ended: "))
            #expect(log.contains("[stderr tail]\nto-stderr"))
        }
    }

    @Test func extraHostArgumentsFollowTheFixedOnesInOrder() async throws {
        let rig = try Rig()
        let extras = ["--log-net-log=/x/net.json", "--net-log-capture-mode=Everything"]
        try await Self.withHost(rig, launcher: rig.launcher(extraHostArguments: extras)) { _ in
            #expect(rig.text("args") == "--socket \(rig.socket.path) --profile \(rig.profile.path) --token-fd 3 \(extras.joined(separator: " "))")
        }
    }

    /// The host's `ParseArgs` keeps the LAST occurrence of --socket/--profile/--token-fd, so the launcher drops extras that repeat them.
    @Test func extraHostArgumentsCannotReplaceTheFixedOnes() async throws {
        let rig = try Rig()
        let extras = ["--socket", "/evil.sock", "--profile=/evil", "--token-fd=9", "--keep=1", "--socketx", "--token-fd", "7"]
        try await Self.withHost(rig, launcher: rig.launcher(extraHostArguments: extras)) { _ in
            #expect(rig.text("args") == "--socket \(rig.socket.path) --profile \(rig.profile.path) --token-fd 3 --keep=1 --socketx")
        }
    }

    @Test(arguments: ["--socket", "--profile", "--token-fd", "--remote-debugging-port", "--remote-debugging-pipe", "--remote-allow-origins"])
    func sanitizerEdgeCases(flag: String) {
        let clean = UnixSocketHostLauncher.sanitizedExtras
        #expect(clean(["--a", "\(flag)=v", "--b"]) == ["--a", "--b"])
        #expect(clean(["--a", flag, "v", "--b"]) == ["--a", "--b"])
        #expect(clean(["--a", flag]) == ["--a"])
        #expect(clean(["--a", flag, "--keep", "--b"]) == ["--a", "--b"])
        #expect(clean(["\(flag)x", "\(flag)x=1", "--c=\(flag)"]) == ["\(flag)x", "\(flag)x=1", "--c=\(flag)"])
        #expect(clean([]).isEmpty)
    }

    /// #343: sandbox-off switches (host `ForbiddenSwitches`) go in every Chromium spelling; only that argument is dropped
    /// (Chromium takes values with `=` only), lookalikes and positional words stay.
    @Test(arguments: ["no-sandbox", "disable-gpu-sandbox", "disable-setuid-sandbox", "single-process", "in-process-gpu",
                      "renderer-cmd-prefix", "utility-cmd-prefix", "gpu-launcher", "browser-subprocess-path"])
    func sanitizerDropsSandboxOffSwitches(name: String) {
        let clean = UnixSocketHostLauncher.sanitizedExtras
        #expect(clean(["--a", "--\(name)", "--b"]) == ["--a", "--b"])
        #expect(clean(["--a", "-\(name)", "--b"]) == ["--a", "--b"])
        #expect(clean(["--\(name)=x", "-\(name)=/bin/sh -c", "--b"]) == ["--b"])
        #expect(clean(["--\(name)", "next"]) == ["next"])
        #expect(clean(["--\(name)x", "--\(name.uppercased())", name, "--c=--\(name)", "---\(name)"])
                == ["--\(name)x", "--\(name.uppercased())", name, "--c=--\(name)", "---\(name)"])
    }

    @Test func sandboxOffSwitchesMatchTheHost() {
        #expect(UnixSocketHostLauncher.sandboxOffSwitches.count == 9)
        #expect(UnixSocketHostLauncher.sanitizedExtras(["--log-net-log=/x", "--no-sandbox", "--net-log-capture-mode=Everything"])
                == ["--log-net-log=/x", "--net-log-capture-mode=Everything"])
    }

    @Test func debugExtraArgumentsSplitOnWhitespaceAndDropEmpties() {
        let key = "PERCOLATOR_BROWSER_HOST_EXTRA_ARGS"
        #if DEBUG
        #expect(UnixSocketHostLauncher.debugExtraArguments(environment: [key: " --a=1\t--b  --c \n"]) == ["--a=1", "--b", "--c"])
        #else
        #expect(UnixSocketHostLauncher.debugExtraArguments(environment: [key: "--a=1 --b"]).isEmpty)
        #endif
        #expect(UnixSocketHostLauncher.debugExtraArguments(environment: [:]).isEmpty)
        #expect(UnixSocketHostLauncher.debugExtraArguments(environment: [key: ""]).isEmpty)
        #expect(UnixSocketHostLauncher.debugExtraArguments(environment: [key: " \t\n "]).isEmpty)
    }

    @Test func timesOutUnavailableWhenNothingListensAndLeavesNoProcess() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        // The deadline passes when the test jumps the clock, once the host runs (a loaded machine may spawn it late).
        let clock = TestNow()
        let launcher = rig.launcher(timeout: .seconds(30), now: clock.now)
        let launching = Task { try await launcher.launch() }
        defer { launching.cancel() } // a failed `#require` never leaves it retrying
        let pid = try #require(await rig.pid())
        clock.jump(.seconds(3600))
        await #expect(throws: BrowserHostError.unavailable("connect timed out")) { _ = try await Self.value(of: launching) }
        #expect(await Self.gone(pid))
    }

    @Test func unavailableAtOnceWhenTheHostExitsBeforeListening() async throws {
        let rig = try Rig(body: "exit 3")
        defer { rig.remove() }
        await Self.expectUnavailable { _ = try await rig.launcher(timeout: .seconds(30)).launch() }
    }

    @Test func unavailableWhenTheAppIsMissing() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let launcher = UnixSocketHostLauncher(appURL: rig.temp.url.appending(path: "Missing.app"), socketURL: rig.socket, profileURL: rig.profile, connectTimeout: .seconds(1))
        await Self.expectUnavailable { _ = try await launcher.launch() }
    }

    /// The spawn itself fails (executable, but its interpreter is missing): `.unavailable`, and no pid record for the
    /// next start's reap.
    @Test func aFailedSpawnLeavesNoPidRecord() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        try FakeExecutable.install("#!/nonexistent/interpreter\n", at: rig.executable)
        let launcher = rig.launcher(timeout: .seconds(2))
        await Self.expectUnavailable { _ = try await launcher.launch() }
        #expect(FileManager.default.fileExists(atPath: rig.runDirectory.path), "the spawn was attempted")
        #expect(!FileManager.default.fileExists(atPath: launcher.pidFileURL.path))
        #expect(rig.text("spawns") == nil, "nothing ran")
    }

    @Test func unavailableWhenTheSocketPathIsTooLong() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let long = rig.temp.url.appending(path: String(repeating: "d", count: 120)).appending(path: "h.sock")
        let launcher = UnixSocketHostLauncher(appURL: rig.app, socketURL: long, profileURL: rig.profile, connectTimeout: .seconds(1))
        await Self.expectUnavailable { _ = try await launcher.launch() }
        #expect(rig.text("pid") == nil)
    }

    // MARK: - Run/profile directories and socket file

    @Test(arguments: ["run", "profile"])
    func refusesADirectoryThatIsNot0700(_ name: String) async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let directory = rig.temp.url.appending(path: name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(chmod(directory.path, 0o777) == 0) // not-an-executable
        await Self.expectUnavailable { _ = try await rig.launcher(timeout: .seconds(1)).launch() }
        #expect(rig.text("pid") == nil)
    }

    @Test(arguments: ["run", "profile"])
    func refusesADirectoryThatIsASymlink(_ name: String) async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let real = rig.temp.url.appending(path: "real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        #expect(chmod(real.path, 0o700) == 0)
        try FileManager.default.createSymbolicLink(at: rig.temp.url.appending(path: name), withDestinationURL: real)
        await Self.expectUnavailable { _ = try await rig.launcher(timeout: .seconds(1)).launch() }
        #expect(rig.text("pid") == nil)
    }

    @Test func replacesAStaleSocketFile() async throws {
        let rig = try Rig()
        try FileManager.default.createDirectory(at: rig.runDirectory, withIntermediateDirectories: true)
        #expect(chmod(rig.runDirectory.path, 0o700) == 0)
        // A socket file nobody listens on (bound, then closed without unlinking).
        let stale = try TestListener.bind(rig.socket.path)
        stale.closeKeepingFile()
        var info = stat()
        #expect(lstat(rig.socket.path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK)
        try await Self.withHost(rig) { host in
            try await host.connection.write(Data("x\n".utf8))
            #expect(await host.peer.readLine() == "x")
        }
    }

    @Test func refusesASocketPathHoldingSomethingElse() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        try FileManager.default.createDirectory(at: rig.runDirectory, withIntermediateDirectories: true)
        #expect(chmod(rig.runDirectory.path, 0o700) == 0)
        try Data("keep".utf8).write(to: rig.socket)
        await Self.expectUnavailable { _ = try await rig.launcher(timeout: .seconds(1)).launch() }
        #expect(try String(contentsOf: rig.socket, encoding: .utf8) == "keep")
        #expect(rig.text("pid") == nil)
    }

    @Test func refusesASymlinkAtTheSocketPath() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        try FileManager.default.createDirectory(at: rig.runDirectory, withIntermediateDirectories: true)
        #expect(chmod(rig.runDirectory.path, 0o700) == 0)
        let real = rig.temp.url.appending(path: "real.sock")
        let listener = try TestListener.bind(real.path)
        defer { listener.close() }
        try FileManager.default.createSymbolicLink(at: rig.socket, withDestinationURL: real)
        await Self.expectUnavailable { _ = try await rig.launcher(timeout: .seconds(1)).launch() }
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: rig.socket.path)) == real.path)
        #expect(rig.text("spawns") == nil)
    }

    @Test func aSocketThatRefusesTheProbeWithEACCESIsRefusedAndKept() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        try FileManager.default.createDirectory(at: rig.runDirectory, withIntermediateDirectories: true)
        #expect(chmod(rig.runDirectory.path, 0o700) == 0)
        let listener = try TestListener.bind(rig.socket.path)
        defer { listener.close() }
        #expect(chmod(rig.socket.path, 0o000) == 0) // connect needs write permission on the socket file
        await #expect(throws: BrowserHostError.unavailable("cannot probe \(rig.socket.path)")) {
            _ = try await rig.launcher(timeout: .seconds(5)).launch()
        }
        var info = stat()
        #expect(lstat(rig.socket.path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK)
        #expect(rig.text("spawns") == nil)
    }

    // MARK: - Live host, instance lock, exit codes

    /// The host's instance lock (`<socket>.lock`, flock for life), as a real host holds it.
    final class InstanceLock: Sendable {
        let fd: Int32

        init(socket: URL) throws {
            fd = open(socket.path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw TestListener.BindFailed(errno: errno) }
        }

        func release() { close(fd) }
    }

    /// Without the lock only `connect` tells: a backlog the probes can't fill. With it, a backlog of 1 that unaccepted
    /// probes fill at once (connect then answers ECONNREFUSED like a stale socket: the lock keeps it live).
    @Test(arguments: [false, true])
    func aLiveSocketIsLeftAloneAndNoHostIsSpawned(holdsLock: Bool) async throws {
        let rig = try Rig()
        defer { rig.remove() }
        try FileManager.default.createDirectory(at: rig.runDirectory, withIntermediateDirectories: true)
        #expect(chmod(rig.runDirectory.path, 0o700) == 0)
        let live = try TestListener.bind(rig.socket.path, backlog: holdsLock ? 1 : 128)
        defer { live.close() }
        let lock = holdsLock ? try InstanceLock(socket: rig.socket) : nil
        defer { lock?.release() }
        // The deadline passes only when the test jumps the clock, after two probes reached the listener (a retry).
        let clock = TestNow()
        let launcher = rig.launcher(timeout: .seconds(30), now: clock.now)
        let launching = Task { try await launcher.launch() }
        defer { launching.cancel() } // a failed `#require` never leaves it retrying
        // Probes are connect + close, no byte.
        for _ in 0 ..< 2 {
            let probe = try #require(await live.accept())
            #expect(await probe.readLine(within: .seconds(1)) == nil)
            probe.close()
        }
        clock.jump(.seconds(3600))
        await #expect(throws: BrowserHostError.unavailable("host already running")) { _ = try await Self.value(of: launching) }
        #expect(rig.text("spawns") == nil)
        var info = stat()
        #expect(lstat(rig.socket.path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK)
    }

    @Test(arguments: [true, false])
    func aQuittingHostIsWaitedOutThenReplaced(unlinks: Bool) async throws {
        let rig = try Rig()
        try FileManager.default.createDirectory(at: rig.runDirectory, withIntermediateDirectories: true)
        #expect(chmod(rig.runDirectory.path, 0o700) == 0)
        let quitting = try TestListener.bind(rig.socket.path, backlog: 1)
        let lock = try InstanceLock(socket: rig.socket)
        let quit = Task {
            try? await Task.sleep(for: .milliseconds(400))
            let spawnedWhileLive = rig.text("spawns") != nil
            if unlinks { quitting.close() } else { quitting.closeKeepingFile() } // the real host unlinks; a crash leaves it
            lock.release()
            return spawnedWhileLive
        }
        try await Self.withHost(rig, launcher: rig.launcher(timeout: .seconds(10))) { host in
            try await host.connection.write(Data("after\n".utf8))
            #expect(await host.peer.readLine() == "after")
        }
        #expect(await quit.value == false, "no spawn while the old host listened")
        quitting.close()
    }

    @Test func aKilledHostIsRelaunchedAtOnce() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let launcher = rig.launcher(timeout: .seconds(10))
        try await Self.withHost(rig, launcher: launcher, removeRig: false) { first in
            let pid = try #require(await rig.pid())
            #expect(kill(pid, SIGKILL) == 0)
            #expect(await Self.gone(pid))
            // The kernel closes a killed host's listener; its socket file stays behind.
            first.listener.closeKeepingFile()
            for name in ["pid", "token"] { try? FileManager.default.removeItem(at: rig.out.appending(path: name)) }
            try await Self.withHost(rig, launcher: launcher, removeRig: false) { second in
                #expect(try #require(await rig.pid()) != pid)
                try await second.connection.write(Data("again\n".utf8))
                #expect(await second.peer.readLine() == "again")
            }
        }
    }

    @Test func aSpawnThatLosesTheInstanceLockIsRetriedUntilItGetsIt() async throws {
        // The first run exits 75 (another host holds the lock), the second gets it.
        let rig = try Rig(prelude: "if [ ! -e \"$OUT/locked-once\" ]; then touch \"$OUT/locked-once\"; exit 75; fi")
        try await Self.withHost(rig, launcher: rig.launcher(timeout: .seconds(10))) { host in
            #expect(rig.text("spawns")?.split(separator: "\n").count == 2)
            try await host.connection.write(Data("locked\n".utf8))
            #expect(await host.peer.readLine() == "locked")
        }
    }

    @Test func aLockAlwaysHeldEndsAsAlreadyRunning() async throws {
        let rig = try Rig(prelude: "exit 75")
        defer { rig.remove() }
        // The deadline passes only when the test jumps the clock, after the launcher respawned (however slow spawns are).
        let clock = TestNow()
        let launcher = rig.launcher(timeout: .seconds(30), now: clock.now)
        let launching = Task { try await launcher.launch().terminate(killAfter: .seconds(2)) }
        let respawned = await Self.eventually { Self.spawnCount(rig) >= 2 }
        clock.jump(.seconds(3600))
        await #expect(throws: BrowserHostError.unavailable("host already running")) { try await Self.value(of: launching) }
        #expect(respawned && Self.spawnCount(rig) >= 2, "respawned while the lock was held")
    }

    @Test func aClockJumpDuringTheLockRetryEndsAsAlreadyRunningAndLeavesNoProcess() async throws {
        let rig = try Rig(prelude: "echo $$ > \"$OUT/early\"; exit 75")
        defer { rig.remove() }
        let clock = TestNow()
        let launcher = rig.launcher(timeout: .seconds(30), now: clock.now)
        let launching = Task { try await launcher.launch().terminate(killAfter: .seconds(2)) }
        // Second spawn: the first one's exit 75 was seen (`contended`), so the deadline passing maps to "already running".
        let spawned = await Self.eventually { Self.spawnCount(rig) >= 2 }
        clock.jump(.seconds(3600))
        await #expect(throws: BrowserHostError.unavailable("host already running")) { try await Self.value(of: launching) }
        #expect(spawned)
        let early = try #require(rig.text("early").flatMap { pid_t($0) })
        #expect(await Self.gone(early), "no process left")
    }

    @Test func exit64IsMisconfiguredAtOnce() async throws {
        let rig = try Rig(prelude: "exit 64")
        defer { rig.remove() }
        await #expect(throws: BrowserHostError.unavailable("host misconfigured")) {
            _ = try await rig.launcher(timeout: .seconds(30)).launch()
        }
        #expect(rig.text("spawns")?.split(separator: "\n").count == 1)
    }

    // MARK: - Token and auth

    @Test func theTokenArrivesOnFD3OnlyAndDiffersPerLaunch() async throws {
        var tokens: [String] = []
        for _ in 0 ..< 2 {
            let rig = try Rig()
            try await Self.withHost(rig) { _ in
                let token = try #require(rig.text("token"))
                #expect(token.count == 64 && token.allSatisfy { "0123456789abcdef".contains($0) })
                let args = rig.text("args") ?? ""
                let env = rig.text("env") ?? ""
                #expect(args.hasSuffix("--token-fd 3"))
                #expect(!args.isEmpty && !args.contains(token))
                #expect(!env.isEmpty && !env.contains(token))
                tokens.append(token)
            }
        }
        #expect(tokens.count == 2 && tokens[0] != tokens[1])
    }

    /// #483: a same-uid process bound on the socket path (here: this test process, not the spawned host) gets nothing:
    /// the launch fails before the token goes out, and the spawned host is terminated.
    @Test func aListenerThatIsNotTheSpawnedHostNeverGetsTheToken() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let launcher = rig.launcher(peerCheck: .spawnedHost)
        let launching = Task { try await launcher.launch() }
        let listener = try await rig.bindOnceStarted()
        defer { listener.close() }
        let peer = try #require(await listener.accept())
        defer { peer.close() }
        await #expect(throws: HostPeerCheck.notTheHost) { _ = try await Self.value(of: launching) }
        #expect(await peer.readLineResult() == .endOfFile, "closed without a byte")
        let pid = try #require(rig.text("pid").flatMap { pid_t($0) })
        #expect(await Self.gone(pid))
    }

    /// The check is built from the spawned host's pid and vets the launch connection.
    @Test func thePeerCheckVetsTheLaunchConnectionWithTheSpawnedPid() async throws {
        let rig = try Rig()
        let seen = Mutex<[pid_t]>([])
        let vetted = Atomic<Int>(0)
        let check = HostPeerCheck { pid in
            seen.withLock { $0.append(pid) }
            return { _ in
                vetted.add(1, ordering: .relaxed)
                return true
            }
        }
        try await Self.withHost(rig, launcher: rig.launcher(peerCheck: check)) { _ in
            let pid = try #require(rig.text("pid").flatMap { pid_t($0) })
            #expect(seen.withLock { $0 } == [pid])
            #expect(vetted.load(ordering: .relaxed) == 1)
        }
    }

    @Test func theTokenPipeReadEndSitsAt16OrAboveAndHoldsJustTheTokenLine() throws {
        let token = try HostToken.make()
        let fd = try HostToken.pipe(token)
        defer { close(fd) }
        #expect(fd >= HostToken.minimumReadFD)
        #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC != 0)
        var buffer = [UInt8](repeating: 0, count: 256)
        var data = Data()
        while true {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { break } // EOF: the write end is already closed
            data.append(contentsOf: buffer[0 ..< count])
        }
        #expect(String(decoding: data, as: UTF8.self) == token + "\n")
    }

    /// Both ends closed, seen through a duplicate of the other end (never by fd number or inode: a parallel test can
    /// reuse the number, and a new pipe can get a freed pipe's inode, #359): the read-end copy reads EOF only once every
    /// write end is closed; the write-end copy fails EPIPE only once every read end is closed. Waited for (`waitFor`): a
    /// parallel test's child forked meanwhile holds copies until its exec closes them (CLOEXEC); a leak never ends.
    @Test func aTokenPipeWriteFailureFailsAndClosesBothEnds() async throws {
        let readCopy = try #require(Self.failedTokenPipe { read, _ in fcntl(read, F_DUPFD_CLOEXEC, 0) })
        defer { close(readCopy) }
        #expect(fcntl(readCopy, F_SETFL, O_NONBLOCK) == 0)
        var byte: UInt8 = 0
        #expect(await waitFor { Darwin.read(readCopy, &byte, 1) == 0 }, "EOF: the write end is closed (EAGAIN while open)")

        let writeCopy = try #require(Self.failedTokenPipe { _, write in fcntl(write, F_DUPFD_CLOEXEC, 0) })
        defer { close(writeCopy) }
        #expect(fcntl(writeCopy, F_SETNOSIGPIPE, 1) == 0)
        #expect(await waitFor { Darwin.write(writeCopy, &byte, 1) == -1 && errno == EPIPE }, "the read end is closed")
    }

    /// Runs `HostToken.pipe` with a failing write; `copy` duplicates one of its ends first. Returns that duplicate.
    private static func failedTokenPipe(copy: @escaping (_ read: Int32, _ write: Int32) -> Int32) -> Int32? {
        let copied = Mutex<Int32?>(nil)
        #expect(throws: BrowserHostError.unavailable("token handoff failed")) {
            _ = try HostToken.pipe(String(repeating: "a", count: 64)) { _, read, write in
                let fd = copy(read, write)
                copied.withLock { $0 = fd >= 0 ? fd : nil }
                return false
            }
        }
        return copied.withLock { $0 }
    }

    @Test func aRandomSourceFailureFailsTheToken() {
        #expect(throws: BrowserHostError.unavailable("token generation failed")) {
            _ = try HostToken.make { _ in errSecAllocate }
        }
    }

    @Test func bytesAfterTheAuthReplyAreDelivered() async throws {
        let rig = try Rig()
        let extra = Data("{\"event\":\"ready\",\"data\":{}}\n{\"part".utf8)
        try await Self.withHost(rig, auth: .accept(extra: extra)) { host in
            host.peer.send(Data("ial\":1}\n".utf8))
            let lines = await firstElements(2, of: host.connection.incoming)
            #expect(lines?.map { String(decoding: $0, as: UTF8.self) } == ["{\"event\":\"ready\",\"data\":{}}", "{\"partial\":1}"])
        }
    }

    enum Rejection: String, CaseIterable, Sendable {
        case closed, refused, wrongID, notAReply, silent
    }

    @Test(arguments: Rejection.allCases)
    func aRejectedAuthFailsTheLaunchAndLeavesNothing(_ rejection: Rejection) async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let answer: AuthAnswer = switch rejection {
        case .closed: .close
        case .refused: .reply("{\"id\":1,\"ok\":false,\"code\":\"invalidRequest\"}")
        case .wrongID: .reply("{\"id\":2,\"ok\":true}")
        case .notAReply: .reply("{\"event\":\"ready\",\"data\":{}}")
        case .silent: .silent
        }
        let serving = Self.serve(rig, auth: answer)
        // One deadline covers spawn, connect and auth, on the frozen clock for every kind; `silent` has the
        // clock jumped past it once the test's end has read the auth line (the launcher is then waiting for the reply).
        let clock = TestNow()
        let jumper = Task {
            guard rejection == .silent else { return }
            _ = try? await Self.value(of: serving)
            clock.jump(.seconds(3600))
        }
        defer { jumper.cancel() }
        await #expect(throws: BrowserHostError.unavailable("host rejected authentication")) {
            _ = try await rig.launcher(timeout: .seconds(30), now: clock.now).launch()
        }
        await withTaskCancellationHandler { await jumper.value } onCancel: { jumper.cancel() }
        // Only `silent` reaches the deadline (jumped above); the others can't wait for it on the frozen clock, so they were
        // rejected at once.
        let (listener, peer) = try await Self.value(of: serving)
        defer {
            peer.close()
            listener.close()
        }
        let pid = try #require(await rig.pid())
        #expect(await Self.gone(pid), "the host is terminated")
        if rejection != .closed {
            // The launcher closed its end (no leaked descriptor): the test's end reads EOF, not a timeout.
            #expect(await peer.readLineResult() == .endOfFile)
        }
    }

    /// The host's refusal of our code signature (#1260): byte-identical to `socket_server.h` `kPeerRefusedLine`
    /// (`socket_server_tests.mm` `RefusedAsPeer`), without its newline.
    static let peerRefusedLine = "{\"id\":0,\"ok\":false,\"code\":\"peerRefused\",\"message\":\"peer code signature rejected\"}"

    @Test func aHostRefusingOurSignatureFailsTheLaunchAsPeerRefused() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let serving = Self.serve(rig, auth: .reply(Self.peerRefusedLine))
        await #expect(throws: BrowserHostError.peerRefused) {
            _ = try await rig.launcher(timeout: .seconds(30), now: TestNow().now).launch()
        }
        let (listener, peer) = try await Self.value(of: serving)
        defer {
            peer.close()
            listener.close()
        }
        let pid = try #require(await rig.pid())
        #expect(await Self.gone(pid), "the host is terminated")
        #expect(await peer.readLineResult() == .endOfFile)
    }

    /// `HostAuth` on a socketpair: the launcher's end non-blocking like a connected host socket.
    static func authPair() throws -> (fd: Int32, peer: TestPeer) {
        var fds: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        var on: Int32 = 1
        for fd in fds { _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) }
        _ = fcntl(fds[0], F_SETFL, fcntl(fds[0], F_GETFL) | O_NONBLOCK)
        return (fds[0], TestPeer(fd: fds[1]))
    }

    @Test func authSendsOneLineAndReturnsWhatFollowsASplitReply() async throws {
        let (fd, peer) = try Self.authPair()
        defer { close(fd); peer.close() }
        let token = String(repeating: "ab", count: 32)
        // Frozen deadline clock: a loaded machine can't run the deadline out between the two halves of the reply.
        let clock = TestNow()
        let deadline = clock.now() + .seconds(30)
        let authenticating = Task { try await HostAuth.authenticate(fd, token: token, deadline: deadline, now: clock.now) }
        defer { authenticating.cancel() }
        let line = try #require(await peer.readLine())
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(json["op"] as? String == "auth" && json["id"] as? Int == 1)
        #expect(json["args"] as? [String: String] == ["token": token])
        peer.send(Data("{\"id\":1,".utf8))
        try await Task.sleep(for: .milliseconds(50))
        peer.send(Data("\"ok\":true}\n{\"event\":\"ready\"".utf8))
        #expect(try await authenticating.value == Data("{\"event\":\"ready\"".utf8))
    }

    @Test(arguments: ["silent", "eof", "oversize"])
    func authFailsWithoutAnOKReply(_ kind: String) async throws {
        let (fd, peer) = try Self.authPair()
        defer { close(fd); peer.close() }
        // Frozen deadline clock: `silent` ends only by the jump; eof/oversize must end without one (waiting for the
        // deadline would hang to the time limit), never judged by wall time on a loaded machine.
        let clock = TestNow()
        let deadline = clock.now() + .seconds(30)
        let authenticating = Task {
            try await HostAuth.authenticate(fd, token: String(repeating: "0", count: 64), deadline: deadline, now: clock.now)
        }
        defer { authenticating.cancel() }
        _ = try #require(await peer.readLine())
        switch kind {
        case "eof": shutdown(peer.fd, SHUT_WR)
        case "oversize": peer.send(Data(repeating: 0x61, count: HostAuth.maxReplyLine + 1))
        default: clock.jump(.seconds(3600))
        }
        await #expect(throws: BrowserHostError.unavailable("host rejected authentication")) { _ = try await Self.value(of: authenticating) }
    }

    /// #1260: the host refuses at accept, before reading a byte (refusal line, then closed): whether our auth line went
    /// out before the close (`afterOurLine`) or failed on the closed socket (`!afterOurLine`), the buffered refusal is
    /// what we report.
    @Test(arguments: [false, true])
    func authReportsAHostRefusingOurSignature(_ afterOurLine: Bool) async throws {
        let (fd, peer) = try Self.authPair()
        defer { close(fd); peer.close() }
        let clock = TestNow()
        let deadline = clock.now() + .seconds(30)
        let refusal = Data((Self.peerRefusedLine + "\n").utf8)
        if !afterOurLine {
            peer.send(refusal)
            peer.close() // gone before our write: it fails (EPIPE), the refusal is still in our receive buffer
        }
        let authenticating = Task {
            try await HostAuth.authenticate(fd, token: String(repeating: "0", count: 64), deadline: deadline, now: clock.now)
        }
        defer { authenticating.cancel() }
        if afterOurLine {
            _ = try #require(await peer.readLine())
            peer.send(refusal)
            shutdown(peer.fd, SHUT_RDWR)
        }
        await #expect(throws: BrowserHostError.peerRefused) { _ = try await Self.value(of: authenticating) }
    }

    /// Only the refusal's own code means "refused our signature": another `ok:false` stays a rejected authentication.
    @Test func anotherRefusalCodeStaysARejectedAuthentication() async throws {
        let (fd, peer) = try Self.authPair()
        defer { close(fd); peer.close() }
        let clock = TestNow()
        let deadline = clock.now() + .seconds(30)
        peer.send(Data("{\"id\":0,\"ok\":false,\"code\":\"invalidRequest\"}\n".utf8))
        shutdown(peer.fd, SHUT_RDWR)
        await #expect(throws: BrowserHostError.unavailable("host rejected authentication")) {
            _ = try await HostAuth.authenticate(fd, token: String(repeating: "0", count: 64), deadline: deadline, now: clock.now)
        }
    }

    // MARK: - Log

    @Test func aLogPastItsCapStartsOverAndGetsTheExitAndStderrTail() async throws {
        let rig = try Rig(body: "echo line-two\necho oops >&2\nexit 4")
        defer { rig.remove() }
        try FileManager.default.createDirectory(at: rig.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(String(repeating: "OLD\n", count: 50).utf8).write(to: rig.log)
        let process = try rig.process()
        await untilCancelled(HostLog.drain(process, to: rig.log, maxBytes: 100))
        let log = try String(contentsOf: rig.log, encoding: .utf8)
        #expect(!log.contains("OLD"))
        #expect(log.hasPrefix("started\nline-two\n[browser host \(process.pid) ended: "))
        #expect(log.hasSuffix("[stderr tail]\noops\n\n"))
    }

    @Test func aLogUnderItsCapIsAppendedTo() async throws {
        let rig = try Rig(body: "exit 0")
        defer { rig.remove() }
        try FileManager.default.createDirectory(at: rig.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("OLD\n".utf8).write(to: rig.log)
        let process = try rig.process()
        await untilCancelled(HostLog.drain(process, to: rig.log, maxBytes: 100))
        let log = try String(contentsOf: rig.log, encoding: .utf8)
        #expect(log.hasPrefix("OLD\nstarted\n[browser host \(process.pid) ended: "))
        #expect(!log.contains("[stderr tail]"))
    }

    @Test func stdoutIsDrainedWithoutALog() async throws {
        // ~200 KiB of stdout (3x a pipe buffer) against a 1 KiB buffer: an undrained host would block on write and never
        // exit. Not more: each 1 KiB is one hop through the cooperative pool, and under a full-package run 2000 lines
        // (~1 MiB) took > 15 s (measured, twice).
        let line = String(repeating: "x", count: 500)
        let rig = try Rig(body: "i=0\nwhile [ $i -lt 400 ]; do echo \(line); i=$((i+1)); done\ntouch \"$OUT/done\"")
        defer { rig.remove() }
        let process = try rig.process(outputHighWater: 1024)
        let drained = HostLog.drain(process, to: nil)
        let finished = await Self.eventually { rig.text("done") != nil }
        // Unblocks the drain task (it waits for the exit) when the host was stuck.
        if !finished { await process.terminate(grace: .seconds(1)) }
        await untilCancelled(drained)
        #expect(finished)
        #expect(!FileManager.default.fileExists(atPath: rig.log.path))
    }

    // MARK: - Lines

    @Test func decodesLinesSplitAcrossReadsAndSeveralPerRead() async throws {
        try await Self.withHost(try Rig()) { host in
            host.peer.send(Data("{\"a\":1}\n{\"b\"".utf8))
            try await Task.sleep(for: .milliseconds(100))
            host.peer.send(Data(":2}\n{\"c\":3}\n".utf8))
            let lines = await firstElements(3, of: host.connection.incoming)
            #expect(lines?.map { String(decoding: $0, as: UTF8.self) } == ["{\"a\":1}", "{\"b\":2}", "{\"c\":3}"])
        }
    }

    @Test func anOversizeLineEndsTheStream() async throws {
        try await Self.withHost(try Rig()) { host in
            host.peer.sendInBackground(Data("{\"ok\":1}\n".utf8) + Data(repeating: 0x61, count: BrowserHostCodec.maxLine + 1) + Data("\n{\"late\":1}\n".utf8))
            // Pushing 32 MiB took over 15 s under load: bounded by the time limit, not `TestTiming.prompt` (#472).
            #expect(await Self.linesUntilEnd(of: host.connection.incoming, within: TestTiming.beyondTheTimeLimit) == ["{\"ok\":1}"])
        }
    }

    @Test func anUnterminatedRunPastTheLimitEndsTheStreamWithoutWaitingForANewline() async throws {
        try await Self.withHost(try Rig()) { host in
            // No newline ever follows and the peer stays open.
            host.peer.sendInBackground(Data("{\"ok\":1}\n".utf8) + Data(repeating: 0x61, count: BrowserHostCodec.maxLine + 1))
            #expect(await Self.linesUntilEnd(of: host.connection.incoming, within: TestTiming.beyondTheTimeLimit) == ["{\"ok\":1}"])
        }
    }

    @Test func droppingTheConnectionWakesAReaderBlockedOnUnreadLines() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        var fds: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        var on: Int32 = 1
        _ = setsockopt(fds[1], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let peer = TestPeer(fd: fds[1])
        let process = try rig.process()
        let exited = Flag()
        do {
            var connection: UnixSocketHostConnection? = UnixSocketHostConnection(fd: fds[0], process: process, now: TestNow().now, onReaderExit: { exited.set() })
            // More than the buffer's high-water mark in whole lines nobody consumes: the reader blocks in `push`.
            var lines = Data()
            let line = Data(repeating: 0x63, count: 1 << 20) + Data("\n".utf8)
            for _ in 0 ..< 40 { lines.append(line) }
            peer.sendInBackground(lines)
            #expect(await Self.eventually { (connection?.bufferedBytes ?? 0) >= BrowserHostCodec.maxLine })
            connection = nil
            #expect(await Self.eventually { exited.isSet })
        }
        peer.close()
        await process.terminate(grace: .seconds(2))
    }

    // MARK: - Writes

    @Test func concurrentWritesArriveAsWholeLines() async throws {
        try await Self.withHost(try Rig()) { host in
            let connection = host.connection
            let payload = String(repeating: "x", count: 64 * 1024)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0 ..< 40 {
                    group.addTask { try await connection.write(Data("\(index):\(payload)\n".utf8)) }
                }
                var received: Set<Int> = []
                for _ in 0 ..< 40 {
                    let line = try #require(await host.peer.readLine())
                    let parts = line.split(separator: ":", maxSplits: 1)
                    try #require(parts.count == 2)
                    #expect(parts[1] == payload[...])
                    if let index = Int(parts[0]) { received.insert(index) }
                }
                try await group.waitForAll()
                #expect(received == Set(0 ..< 40))
            }
        }
    }

    /// The peer never reads: the socket buffers fill and a big write stops making progress.
    static let stuckLine = Data(repeating: 0x62, count: 8 * 1024 * 1024) + Data("\n".utf8)

    /// The stuck-write limit is far past the time limit: only the cancellation can end the write (#402).
    @Test func aStuckWriteHonoursCancellation() async throws {
        let rig = try Rig()
        try await Self.withHost(rig, launcher: rig.launcher(stuckWriteLimit: .seconds(3600))) { host in
            let connection = host.connection
            let writing = Task { try await connection.write(Self.stuckLine) }
            try await Task.sleep(for: .milliseconds(300))
            writing.cancel()
            await #expect(throws: CancellationError.self) {
                try await withTaskCancellationHandler { try await writing.value } onCancel: { writing.cancel() }
            }
        }
    }

    /// The limit is timed by the launcher's `now` (#775): on a frozen clock the stalled write goes on until the clock
    /// jumps past the limit. A limit that never fires runs into the time limit (#402).
    @Test func aWriteWithoutProgressFailsAfterTheStuckWriteLimit() async throws {
        let rig = try Rig()
        let clock = TestNow()
        try await Self.withHost(rig, launcher: rig.launcher(stuckWriteLimit: .seconds(10), now: clock.now)) { host in
            let connection = host.connection
            #expect(connection.stuckWriteLimit == .seconds(10))
            let launchReads = clock.reads
            let writing = Task { try await connection.write(Self.stuckLine) }
            defer { writing.cancel() }
            // Two reads: the stall's start is on the clock, and a later look at it still found the limit not passed.
            #expect(await Self.eventually { clock.reads >= launchReads + 2 })
            #expect(connection.isWriting, "still writing: the clock has not moved")
            clock.jump(.seconds(10))
            await #expect(throws: BrowserHostError.unavailable("write stalled")) {
                try await withTaskCancellationHandler { try await writing.value } onCancel: { writing.cancel() }
            }
        }
    }

    @Test func aWriterCancelledWhileQueuedLeavesWithoutWritingAndTheHolderFinishes() async throws {
        try await Self.withHost(try Rig()) { host in
            let connection = host.connection
            let holder = Task { try await connection.write(Self.stuckLine) }
            // The holder must have the line before the second writer starts: a fixed sleep let that writer win the
            // gate under load, so it wrote instead of queueing (#610).
            #expect(await Self.eventually { connection.isWriting })
            let queued = Task { try await connection.write(Data("queued\n".utf8)) }
            #expect(await Self.eventually { connection.queuedWriters == 1 })
            queued.cancel()
            do {
                try await queued.value
                Issue.record("the queued write should have thrown")
            } catch {
                #expect(error is CancellationError)
            }
            #expect(connection.queuedWriters == 0)
            // The holder is unaffected: its whole line arrives once the peer reads, and nothing after it.
            let line = try #require(await host.peer.readLine())
            #expect(line.utf8.count == Self.stuckLine.count - 1)
            try await holder.value
            #expect(await host.peer.readLine(within: .milliseconds(500)) == nil)
        }
    }

    @Test func incomingEndsWhenTheHostExits() async throws {
        let rig = try Rig(body: "while [ ! -e \"$OUT/go\" ]; do sleep 0.05; done\nexit 0")
        try await Self.withHost(rig) { host in
            // The peer (standing in for the host's socket) stays open: only the process exit ends the stream.
            try Data().write(to: rig.out.appending(path: "go"))
            #expect(await Self.linesUntilEnd(of: host.connection.incoming) == [])
        }
    }

    // MARK: - Terminate

    @Test func terminateStopsTheHostWithSIGTERM() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let pid = try #require(await rig.pid())
            // The SIGKILL fallback is far past the time limit: only the SIGTERM can end the host in time (#402).
            await host.connection.terminate(killAfter: .seconds(3600))
            #expect(!Self.alive(pid))
            #expect(await host.peer.readLine(within: .seconds(5)) == nil)
        }
    }

    @Test func terminateKillsAHostThatIgnoresSIGTERM() async throws {
        let rig = try Rig.ignoringTerm()
        let clock = TestNow()
        try await Self.withHost(rig, launcher: rig.launcher(now: clock.now)) { host in
            let pid = try #require(await rig.pid())
            let connection = host.connection
            let launchReads = clock.reads
            // `killAfter` is timed by the launcher's `now` (#775): on the frozen clock the TERMed host is left alone
            // until the clock jumps past it, then killed.
            let terminating = Task { await connection.terminate(killAfter: .seconds(6)) }
            // Two reads: the deadline is on the clock, and a later look found it not passed.
            #expect(await Self.eventually { clock.reads >= launchReads + 2 })
            #expect(connection.hostTermination == nil, "not killed before killAfter")
            clock.jump(.seconds(6))
            _ = await untilCancelled(terminating)
            #expect(connection.hostTermination == .signaled(SIGKILL))
            #expect(!Self.alive(pid))
        }
    }

    // MARK: - Location

    @Test func locateFindsTheAppInACandidateDirectory() throws {
        let rig = try Rig()
        defer { rig.remove() }
        let directory = rig.temp.url.appending(path: "Helpers")
        let empty = rig.temp.url.appending(path: "Empty")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let app = directory.appending(path: BrowserHostLocation.appName)
        try rig.ownExecutable() // a copy of the symlink would chmod the shared master below
        try FileManager.default.copyItem(at: rig.app, to: app) // not-an-executable: never run, chmodded below

        #expect(BrowserHostLocation.locate(in: [empty, directory])?.path == app.path)
        #expect(BrowserHostLocation.locate(in: [empty]) == nil)
        // An app without an executable is not installed.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: app.appending(path: "Contents/MacOS/\(BrowserHostLocation.executableName)").path)
        #expect(BrowserHostLocation.locate(in: [directory]) == nil)
    }

    // MARK: - Standard paths

    @Test func standardDerivesSocketProfileAndLogFromTheHome() {
        let user = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        let app = URL(fileURLWithPath: "/Applications/Percolator.app/Contents/Helpers/\(BrowserHostLocation.appName)")
        let debug = UnixSocketHostLauncher.standard(
            home: PercolatorHome.root(environment: [:], homeDirectory: user, debug: true), appURL: app)
        let release = UnixSocketHostLauncher.standard(
            home: PercolatorHome.root(environment: [:], homeDirectory: user, debug: false), appURL: app)
        #expect(debug.appURL == app)
        #expect(debug.socketURL.path == "/Users/someone/.percolator-dev/run/browser-host.sock")
        #expect(debug.profileURL.path == "/Users/someone/.percolator-dev/browser-profile")
        #expect(debug.logURL?.path == "/Users/someone/.percolator-dev/logs/browser-host.log")
        #expect(release.socketURL.path == "/Users/someone/.percolator/run/browser-host.sock")
        #expect(release.profileURL.path == "/Users/someone/.percolator/browser-profile")
        #expect(release.logURL?.path == "/Users/someone/.percolator/logs/browser-host.log")
        #expect(debug.connectTimeout == .seconds(15))
    }

    @Test(arguments: [true, false])
    func standardSocketFitsSunPathForThisUsersHome(debug: Bool) {
        let home = PercolatorHome.root(environment: [:], debug: debug)
        let launcher = UnixSocketHostLauncher.standard(home: home, appURL: URL(fileURLWithPath: "/x.app"))
        let bytes = launcher.socketURL.path.utf8.count
        #expect(bytes <= PercolatorHome.maxSocketPathBytes, "\(launcher.socketURL.path): \(bytes) bytes")
    }

    @Test func standardWithAnOverlongHomeFailsClearlyBeforeTouchingAnything() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let home = rig.temp.url.appending(path: String(repeating: "h", count: 120), directoryHint: .isDirectory)
        let launcher = UnixSocketHostLauncher.standard(home: home, appURL: rig.app)
        await Self.expectUnavailable { _ = try await launcher.launch() }
        #expect(!FileManager.default.fileExists(atPath: home.path))
        #expect(rig.text("pid") == nil)
    }

    @Test func buildProviderRereadsTheBundleEachCall() throws {
        let rig = try Rig()
        defer { rig.remove() }
        try rig.ownExecutable()
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "7"], format: .xml, options: 0)
        try plist.write(to: rig.app.appending(path: "Contents/Info.plist"))
        let provider = BrowserHostLocation.buildProvider(of: rig.app)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: rig.executable.path)
        #expect(provider() == "7-1000000")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3_000_000)], ofItemAtPath: rig.executable.path)
        #expect(provider() == "7-3000000")
        #expect(UnixSocketHostLauncher(appURL: rig.app, socketURL: rig.temp.url, profileURL: rig.temp.url).bundledBuild() == "7-3000000")
    }

    @Test func buildCombinesBundleVersionAndExecutableMtime() throws {
        let rig = try Rig()
        defer { rig.remove() }
        try rig.ownExecutable()
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "42"], format: .xml, options: 0)
        try plist.write(to: rig.app.appending(path: "Contents/Info.plist"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: rig.executable.path)
        #expect(BrowserHostLocation.build(of: rig.app) == "42-1000000")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: rig.executable.path)
        #expect(BrowserHostLocation.build(of: rig.app) == "42-2000000")
        #expect(BrowserHostLocation.build(of: rig.temp.url.appending(path: "Missing.app")) == nil)
    }
}

private final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}

// MARK: - Test peer (stands in for the host's end of the socket)

/// A listening AF_UNIX socket bound by the test.
final class TestListener: Sendable {
    let fd: Int32
    let path: String
    private let closed = Mutex(false)

    private init(fd: Int32, path: String) {
        self.fd = fd
        self.path = path
    }

    struct BindFailed: Error {
        var errno: Int32
    }

    static func bind(_ path: String, backlog: Int32 = 8) throws -> TestListener {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BindFailed(errno: errno) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes.prefix(buffer.count - 1))
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, backlog) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw BindFailed(errno: code)
        }
        return TestListener(fd: fd, path: path)
    }

    /// Binds once the path is free and its directory exists, retrying every 20 ms until the test's time limit cancels.
    static func bindEventually(_ path: String) async throws -> TestListener {
        while true {
            do {
                return try bind(path)
            } catch {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    /// One accepted connection, or nil within `timeout`.
    func accept(within timeout: Duration = TestTiming.prompt) async -> TestPeer? {
        let fd = fd
        let milliseconds = Int32(timeout.components.seconds * 1000)
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&poller, 1, milliseconds) == 1 else { return continuation.resume(returning: nil) }
                let accepted = Darwin.accept(fd, nil, nil)
                guard accepted >= 0 else { return continuation.resume(returning: nil) }
                var on: Int32 = 1
                setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                continuation.resume(returning: TestPeer(fd: accepted))
            }
        }
    }

    /// Idempotent (a test may close early; `withHost` closes again).
    func close() {
        guard closeOnce() else { return }
        unlink(path)
    }

    func closeKeepingFile() {
        _ = closeOnce()
    }

    private func closeOnce() -> Bool {
        closed.withLock { closed in
            guard !closed else { return false }
            closed = true
            Darwin.close(fd)
            return true
        }
    }
}

/// The accepted end: blocking reads/writes on threads.
final class TestPeer: Sendable {
    let fd: Int32
    private let pending = Mutex(Data())
    private let closed = Mutex(false)

    init(fd: Int32) {
        self.fd = fd
    }

    func send(_ data: Data) {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return }
                offset += written
            }
        }
    }

    /// Writes on a thread (the reader may stop reading part way: the write then fails with EPIPE, never SIGPIPE).
    func sendInBackground(_ data: Data) {
        Thread.detachNewThread { self.send(data) }
    }

    /// What one `readLineResult` saw.
    enum LineRead: Equatable, Sendable {
        case line(String)
        case endOfFile
        case timedOut
    }

    /// The next line (without its newline), or nil at EOF or after `timeout`.
    func readLineBlocking(within timeout: Duration = TestTiming.prompt) -> String? {
        guard case let .line(line) = readLineResultBlocking(within: timeout) else { return nil }
        return line
    }

    /// As `readLineBlocking`, telling EOF (or a read error) apart from the timeout, so a test can assert the other end
    /// closed without timing the read (#402).
    func readLineResult(within timeout: Duration = TestTiming.prompt) async -> LineRead {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: self.readLineResultBlocking(within: timeout)) }
        }
    }

    private func readLineResultBlocking(within timeout: Duration) -> LineRead {
        let deadline = ContinuousClock.now + timeout
        var chunk = [UInt8](repeating: 0, count: 256 * 1024)
        /// Bytes of `pending` already known to hold no newline.
        var scanned = 0
        while true {
            if let line = pending.withLock({ buffer -> String? in
                guard let newline = buffer[(buffer.startIndex + scanned)...].firstIndex(of: 0x0A) else {
                    scanned = buffer.count
                    return nil
                }
                let line = String(decoding: buffer[buffer.startIndex ..< newline], as: UTF8.self)
                buffer = Data(buffer[buffer.index(after: newline)...])
                return line
            }) {
                return .line(line)
            }
            let left = deadline - ContinuousClock.now
            guard left > .zero else { return .timedOut }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let milliseconds = Int32(max(1, left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000))
            let ready = poll(&poller, 1, milliseconds)
            if ready < 0, errno == EINTR { continue }
            guard ready == 1 else { return ready == 0 ? .timedOut : .endOfFile }
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return .endOfFile }
            pending.withLock { $0.append(contentsOf: chunk[0 ..< count]) }
        }
    }

    func readLine(within timeout: Duration = TestTiming.prompt) async -> String? {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: self.readLineBlocking(within: timeout)) }
        }
    }

    /// Idempotent.
    func close() {
        closed.withLock { closed in
            guard !closed else { return }
            closed = true
            Darwin.close(fd)
        }
    }
}
