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

        init(body: String = "exec sleep 30") throws {
            temp = try TempDir()
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let script = """
            #!/bin/sh
            OUT='\(out.path)'
            echo $$ > "$OUT/pid"
            echo "$@" > "$OUT/args"
            env > "$OUT/env"
            pwd > "$OUT/cwd"
            echo started
            \(body)

            """
            try Data(script.utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }

        func launcher(timeout: Duration = .seconds(20), stuckWriteLimit: Duration = UnixSocketHostConnection.defaultStuckWriteLimit) -> UnixSocketHostLauncher {
            UnixSocketHostLauncher(appURL: app, socketURL: socket, profileURL: profile, connectTimeout: timeout, logURL: log, stuckWriteLimit: stuckWriteLimit)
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

        /// The script's pid, once it has written it.
        func pid(within timeout: Duration = TestTiming.prompt) async -> pid_t? {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if let text = text("pid"), let pid = pid_t(text) { return pid }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return nil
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

    struct Host {
        let connection: UnixSocketHostConnection
        let listener: TestListener
        let peer: TestPeer
    }

    /// Launches `rig`'s host, binds and accepts, runs `body`, then ALWAYS terminates the host, closes both ends and
    /// removes the rig (also when `body` or a `#require` throws), so no fake host outlives a failing test.
    static func withHost(
        _ rig: Rig, launcher: UnixSocketHostLauncher? = nil, bindAfter delay: Duration = .zero, _ body: (Host) async throws -> Void
    ) async throws {
        let listening = Task { try await rig.bindOnceStarted(after: delay) }
        var connection: (any BrowserHostConnection)?
        var peer: TestPeer?
        do {
            let launched = try await (launcher ?? rig.launcher()).launch()
            connection = launched
            let listener = try await listening.value
            let accepted = try #require(await listener.accept())
            peer = accepted
            try await body(Host(connection: try #require(launched as? UnixSocketHostConnection), listener: listener, peer: accepted))
        } catch {
            await cleanUp(rig, listening, connection, peer)
            throw error
        }
        await cleanUp(rig, listening, connection, peer)
    }

    private static func cleanUp(_ rig: Rig, _ listening: Task<TestListener, any Error>, _ connection: (any BrowserHostConnection)?, _ peer: TestPeer?) async {
        listening.cancel()
        await connection?.terminate(killAfter: .seconds(2))
        peer?.close()
        (try? await listening.value)?.close()
        rig.remove()
    }

    static func alive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0
    }

    /// Waits for `pid` to be gone (reaped by the launcher's process group).
    static func gone(_ pid: pid_t, within timeout: Duration = TestTiming.prompt) async -> Bool {
        await eventually(within: timeout) { !alive(pid) }
    }

    static func eventually(within timeout: Duration = TestTiming.prompt, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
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

    @Test func connectsWhenTheSocketAppearsLateAndPassesArgumentsEnvironmentAndDirectory() async throws {
        let rig = try Rig(body: "echo to-stderr >&2\nexec sleep 30")
        try await Self.withHost(rig, bindAfter: .milliseconds(300)) { host in
            let pid = try #require(await rig.pid())
            #expect(rig.text("args") == "--socket \(rig.socket.path) --profile \(rig.profile.path)")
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
            await host.connection.logFlushed()
            let log = try String(contentsOf: rig.log, encoding: .utf8)
            #expect(log.contains("started\n"))
            #expect(log.contains("[browser host \(pid) ended: "))
            #expect(log.contains("[stderr tail]\nto-stderr"))
        }
    }

    @Test func timesOutUnavailableWhenNothingListensAndLeavesNoProcess() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let started = ContinuousClock.now
        await Self.expectUnavailable { _ = try await rig.launcher(timeout: .milliseconds(400)).launch() }
        #expect(ContinuousClock.now - started >= .milliseconds(400))
        let pid = try #require(await rig.pid())
        #expect(await Self.gone(pid))
    }

    @Test func unavailableAtOnceWhenTheHostExitsBeforeListening() async throws {
        let rig = try Rig(body: "exit 3")
        defer { rig.remove() }
        let started = ContinuousClock.now
        await Self.expectUnavailable { _ = try await rig.launcher(timeout: .seconds(30)).launch() }
        #expect(ContinuousClock.now - started < TestTiming.prompt)
    }

    @Test func unavailableWhenTheAppIsMissing() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let launcher = UnixSocketHostLauncher(appURL: rig.temp.url.appending(path: "Missing.app"), socketURL: rig.socket, profileURL: rig.profile, connectTimeout: .seconds(1))
        await Self.expectUnavailable { _ = try await launcher.launch() }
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
        #expect(chmod(directory.path, 0o777) == 0)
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

    // MARK: - Log

    @Test func aLogPastItsCapStartsOverAndGetsTheExitAndStderrTail() async throws {
        let rig = try Rig(body: "echo line-two\necho oops >&2\nexit 4")
        defer { rig.remove() }
        try FileManager.default.createDirectory(at: rig.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(String(repeating: "OLD\n", count: 50).utf8).write(to: rig.log)
        let process = try rig.process()
        await HostLog.drain(process, to: rig.log, maxBytes: 100).value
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
        await HostLog.drain(process, to: rig.log, maxBytes: 100).value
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
        await drained.value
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
            #expect(await Self.linesUntilEnd(of: host.connection.incoming) == ["{\"ok\":1}"])
        }
    }

    @Test func anUnterminatedRunPastTheLimitEndsTheStreamWithoutWaitingForANewline() async throws {
        try await Self.withHost(try Rig()) { host in
            // No newline ever follows and the peer stays open.
            host.peer.sendInBackground(Data("{\"ok\":1}\n".utf8) + Data(repeating: 0x61, count: BrowserHostCodec.maxLine + 1))
            #expect(await Self.linesUntilEnd(of: host.connection.incoming) == ["{\"ok\":1}"])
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
            var connection: UnixSocketHostConnection? = UnixSocketHostConnection(fd: fds[0], process: process, onReaderExit: { exited.set() })
            // More than the buffer's high-water mark in whole lines nobody consumes: the reader blocks in `push`.
            var lines = Data()
            let line = Data(repeating: 0x63, count: 1 << 20) + Data("\n".utf8)
            for _ in 0 ..< 40 { lines.append(line) }
            peer.sendInBackground(lines)
            #expect(await Self.eventually { (connection?.bufferedBytes ?? 0) >= BrowserHostCodec.maxLine })
            connection = nil
            #expect(await Self.eventually(within: .seconds(5)) { exited.isSet })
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
                    #expect(parts.count == 2 && parts[1] == payload[...])
                    if let index = Int(parts[0]) { received.insert(index) }
                }
                try await group.waitForAll()
                #expect(received == Set(0 ..< 40))
            }
        }
    }

    /// The peer never reads: the socket buffers fill and a big write stops making progress.
    static let stuckLine = Data(repeating: 0x62, count: 8 * 1024 * 1024) + Data("\n".utf8)

    @Test func aStuckWriteHonoursCancellation() async throws {
        try await Self.withHost(try Rig()) { host in
            let connection = host.connection
            let writing = Task { try await connection.write(Self.stuckLine) }
            try await Task.sleep(for: .milliseconds(300))
            let started = ContinuousClock.now
            writing.cancel()
            await #expect(throws: (any Error).self) { try await writing.value }
            #expect(ContinuousClock.now - started < TestTiming.prompt)
        }
    }

    @Test func aWriteWithoutProgressFailsAfterTheStuckWriteLimit() async throws {
        let rig = try Rig()
        try await Self.withHost(rig, launcher: rig.launcher(stuckWriteLimit: .milliseconds(300))) { host in
            #expect(host.connection.stuckWriteLimit == .milliseconds(300))
            let started = ContinuousClock.now
            await #expect(throws: BrowserHostError.unavailable("write stalled")) { try await host.connection.write(Self.stuckLine) }
            let elapsed = ContinuousClock.now - started
            #expect(elapsed >= .milliseconds(300) && elapsed < TestTiming.prompt)
        }
    }

    @Test func aWriterCancelledWhileQueuedLeavesWithoutWritingAndTheHolderFinishes() async throws {
        try await Self.withHost(try Rig()) { host in
            let connection = host.connection
            let holder = Task { try await connection.write(Self.stuckLine) }
            try await Task.sleep(for: .milliseconds(100))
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
            let started = ContinuousClock.now
            await host.connection.terminate(killAfter: .seconds(10))
            #expect(ContinuousClock.now - started < .seconds(10))
            #expect(!Self.alive(pid))
            #expect(await host.peer.readLine(within: .seconds(5)) == nil)
        }
    }

    @Test func terminateKillsAHostThatIgnoresSIGTERM() async throws {
        let rig = try Rig(body: "trap '' TERM\nwhile :; do sleep 0.1; done")
        try await Self.withHost(rig) { host in
            let pid = try #require(await rig.pid())
            let started = ContinuousClock.now
            await host.connection.terminate(killAfter: .milliseconds(500))
            #expect(ContinuousClock.now - started >= .milliseconds(500))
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
        try FileManager.default.copyItem(at: rig.app, to: app)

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

    private init(fd: Int32, path: String) {
        self.fd = fd
        self.path = path
    }

    struct BindFailed: Error {
        var errno: Int32
    }

    static func bind(_ path: String) throws -> TestListener {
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
        guard bound == 0, listen(fd, 8) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw BindFailed(errno: code)
        }
        return TestListener(fd: fd, path: path)
    }

    /// Binds once the path is free and its directory exists, retrying every 20 ms.
    static func bindEventually(_ path: String, within timeout: Duration = TestTiming.prompt) async throws -> TestListener {
        let deadline = ContinuousClock.now + timeout
        while true {
            do {
                return try bind(path)
            } catch {
                if ContinuousClock.now >= deadline { throw error }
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

    func close() {
        Darwin.close(fd)
        unlink(path)
    }

    func closeKeepingFile() {
        Darwin.close(fd)
    }
}

/// The accepted end: blocking reads/writes on threads.
final class TestPeer: Sendable {
    let fd: Int32
    private let pending = Mutex(Data())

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

    /// The next line (without its newline), or nil at EOF or after `timeout`.
    func readLineBlocking(within timeout: Duration = TestTiming.prompt) -> String? {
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
                return line
            }
            let left = deadline - ContinuousClock.now
            guard left > .zero else { return nil }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let milliseconds = Int32(max(1, left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000))
            guard poll(&poller, 1, milliseconds) == 1 else { return nil }
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            pending.withLock { $0.append(contentsOf: chunk[0 ..< count]) }
        }
    }

    func readLine(within timeout: Duration = TestTiming.prompt) async -> String? {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: self.readLineBlocking(within: timeout)) }
        }
    }

    func close() {
        Darwin.close(fd)
    }
}
