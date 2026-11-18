import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct LineSplitterTests {
    func lines(_ text: String) -> ProcessOutput { .line(Data(text.utf8)) }

    @Test func splitsAcrossChunksAndSkipsEmptyLines() {
        var splitter = LineSplitter(maxLineLength: 100)
        #expect(splitter.append(Data("one\ntw".utf8)) == [lines("one")])
        #expect(splitter.append(Data("o\n\nthree".utf8)) == [lines("two")])
        #expect(splitter.finish() == lines("three"))
        #expect(splitter.finish() == nil)
    }

    @Test func dropsOversizedLinesAndRecovers() {
        var splitter = LineSplitter(maxLineLength: 4)
        #expect(splitter.append(Data("abc".utf8)).isEmpty)
        #expect(splitter.append(Data("defgh".utf8)).isEmpty)
        #expect(splitter.append(Data("ij\nok\n".utf8)) == [.oversizedLine(10), lines("ok")])
        #expect(splitter.append(Data("toolong\n".utf8)) == [.oversizedLine(7)])
    }
}

@Suite(.timeLimit(.minutes(1))) struct ManagedProcessTests {
    static let shell = URL(fileURLWithPath: "/bin/sh")

    func launch(_ script: String, environment: [String: String] = ["PATH": "/usr/bin:/bin"], directory: URL = URL(fileURLWithPath: "/"), maxLineLength: Int = ManagedProcess.defaultMaxLineLength) throws -> ManagedProcess {
        try ManagedProcess.launch(
            ProcessConfiguration(executable: Self.shell, arguments: ["-c", script], environment: environment, currentDirectory: directory),
            maxLineLength: maxLineLength
        )
    }

    func collect(_ process: ManagedProcess) async -> [String] {
        var lines: [String] = []
        for await output in process.output {
            if case let .line(data) = output { lines.append(String(decoding: data, as: UTF8.self)) }
        }
        return lines
    }

    func launchInheriting(_ script: String, _ fds: [Int32: Int32]) throws -> ManagedProcess {
        try ManagedProcess.launch(ProcessConfiguration(
            executable: Self.shell, arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
            currentDirectory: URL(fileURLWithPath: "/"), inheritedFDs: fds))
    }

    func makePipe() -> (read: Int32, write: Int32) {
        var fds: [Int32] = [-1, -1]
        #expect(pipe(&fds) == 0)
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        return (fds[0], fds[1])
    }

    func send(_ text: String, to fd: Int32) {
        _ = Array(text.utf8).withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    @Test(.timeLimit(.minutes(1)))
    func inheritedFDReachesChild() async throws {
        let p = makePipe()
        defer { close(p.read) }
        let process = try launchInheriting("read line <&3; echo got:$line", [3: p.read])
        send("hello\n", to: p.write)
        #expect(await collect(process) == ["got:hello"])
    }

    @Test(.timeLimit(.minutes(1)))
    func unlistedFDIsNotInherited() async throws {
        let p = makePipe()
        defer { close(p.read); close(p.write) }
        // The unlisted write end keeps its number in the parent; the child must not have it.
        let process = try launchInheriting("if (echo x >&\(p.write)) 2>/dev/null; then echo leaked; else echo closed; fi; test -e /dev/fd/3 && echo listed", [3: p.read])
        #expect(await collect(process) == ["closed", "listed"])
    }

    @Test(.timeLimit(.minutes(1)))
    func sourceEqualToTargetIsInherited() async throws {
        let p = makePipe()
        let high = fcntl(p.read, F_DUPFD_CLOEXEC, 50)
        close(p.read)
        defer { close(high) }
        let process = try launchInheriting("read line <&\(high); echo got:$line", [high: high])
        send("same\n", to: p.write)
        #expect(await collect(process) == ["got:same"])
    }

    @Test(.timeLimit(.minutes(1)))
    func twoMappingsAtOnce() async throws {
        let a = makePipe(), b = makePipe()
        defer { close(a.read); close(b.read) }
        let process = try launchInheriting("read x <&3; read y <&7; echo $x$y", [3: a.read, 7: b.read])
        send("A\n", to: a.write)
        send("B\n", to: b.write)
        #expect(await collect(process) == ["AB"])
    }

    @Test(.timeLimit(.minutes(1)))
    func stdioSourceMapsToHigherTarget() async throws {
        // Source 2 (the test runner's stderr) delivered at fd 3; stdio dup2s must not disturb it.
        let process = try launchInheriting("test -e /dev/fd/3 && echo ok", [3: 2])
        #expect(await collect(process) == ["ok"])
    }

    @Test
    func invalidMappingsThrow() throws {
        let p = makePipe()
        defer { close(p.read); close(p.write) }
        for target: Int32 in [0, 1, 2] {
            #expect(throws: ManagedProcessError.spawnFailed(errno: EINVAL)) { try launchInheriting("true", [target: p.read]) }
        }
        #expect(throws: ManagedProcessError.spawnFailed(errno: EBADF)) { try launchInheriting("true", [3: 987_654]) }
        #expect(throws: ManagedProcessError.spawnFailed(errno: EINVAL)) { try launchInheriting("true", [p.read: p.write, p.write: p.read]) }
    }

    /// The daemon-with-closed-stdio case without closing the test runner's stdio: a stdio end that sits on an inherited
    /// target, or on fd 0-2, is moved above every target (same pipe, CLOEXEC); the others are kept as they are.
    @Test
    func stdioEndsOnInheritedTargetsOrStdioAreRelocated() throws {
        let a = makePipe(), b = makePipe()
        defer { [a.read, a.write, b.read, b.write].forEach { close($0) } }
        func inode(_ fd: Int32) -> ino_t {
            var info = stat()
            #expect(fstat(fd, &info) == 0)
            return info.st_ino
        }
        let target = a.read
        let (ends, copies) = try ManagedProcess.relocate(stdioEnds: [a.read, b.write, STDERR_FILENO], awayFrom: [target: b.read])
        defer { copies.forEach { close($0) } }
        #expect(copies.count == 2 && ends[1] == b.write)
        #expect(ends[0] > target && ends[0] != b.read && inode(ends[0]) == inode(a.read))
        #expect(ends[2] > target && inode(ends[2]) == inode(STDERR_FILENO))
        for copy in copies { #expect(fcntl(copy, F_GETFD) & FD_CLOEXEC != 0) }
        #expect(try ManagedProcess.relocate(stdioEnds: [a.write, b.write, b.read], awayFrom: [:]).copies.isEmpty)
    }

    @Test
    func writeWithDeadlineThrowsWhenPipeStaysFull() async throws {
        let process = try launch("sleep 600")
        defer { Task { await process.terminate() } }
        #expect(throws: ManagedProcessError.writeTimedOut) {
            try process.write(Data(repeating: 0x61, count: 2 << 20), deadline: ContinuousClock.now.advanced(by: .milliseconds(200)))
        }
    }

    @Test
    func writeWithDeadlineSucceedsWhenChildDrains() async throws {
        let process = try launch("cat > /dev/null")
        defer { Task { await process.terminate() } }
        try process.write(Data(repeating: 0x61, count: 2 << 20), deadline: ContinuousClock.now.advanced(by: .seconds(10)))
    }

    @Test(.timeLimit(.minutes(1)))
    func keepsAStdoutTailWithThePartialLastLineWhenAsked() async throws {
        let process = try ManagedProcess.launch(
            ProcessConfiguration(
                executable: Self.shell, arguments: ["-c", "printf 'one\\nPaste code > '; read line; echo got $line"],
                environment: ["PATH": "/usr/bin:/bin"], currentDirectory: URL(fileURLWithPath: "/")
            ),
            keepsStdoutTail: true
        )
        let drain = Task.detached { for await _ in process.output {} }
        #expect(await TerminalProbe.eventually { process.stdoutText.hasSuffix("Paste code > ") })
        try process.write(Data("abc\n".utf8))
        #expect(await untilCancelled { await process.waitForExit() } == .exited(0))
        #expect(process.stdoutText == "one\nPaste code > got abc\n")
        drain.cancel()
    }

    @Test(.timeLimit(.minutes(1)))
    func keepsNoStdoutTailByDefault() async throws {
        let process = try launch("echo hello")
        #expect(await collect(process) == ["hello"])
        #expect(process.stdoutText.isEmpty)
    }

    /// Dropping the process without `terminate` closes the child's stdin (#496): the reader threads must not keep it
    /// alive, or a child reading stdin until EOF (an agent, a fake) never exits and its readers never end.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func droppingTheProcessClosesStdinSoAReadingChildExits(keepsStdoutTail: Bool) async throws {
        var process: ManagedProcess? = try ManagedProcess.launch(
            ProcessConfiguration(
                executable: Self.shell, arguments: ["-c", "cat >/dev/null; echo done"],
                environment: ["PATH": "/usr/bin:/bin"], currentDirectory: URL(fileURLWithPath: "/")
            ),
            registry: ProcessGroupRegistry(), keepsStdoutTail: keepsStdoutTail
        )
        let group = try #require(process?.group)
        weak let dropped = process
        process = nil
        #expect(dropped == nil, "a reader thread still holds the process")
        #expect(await untilCancelled { await group.waitForExit() } == .exited(0))
        if group.termination == nil { group.signal(SIGKILL) }
    }

    @Test(.timeLimit(.minutes(1)))
    func reportsLinesStderrAndExitStatus() async throws {
        let process = try launch(#"printf 'one\ntwo\n'; echo oops >&2; exit 3"#)
        #expect(await collect(process) == ["one", "two"])
        #expect(await process.waitForExit() == .exited(3))
        #expect(process.stderrText.contains("oops"))
    }

    @Test(.timeLimit(.minutes(1)))
    func childGetsExactlyTheGivenEnvironmentAndDirectory() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let process = try launch(#"pwd; echo "$FOO"; echo "${HOME:-unset}""#, environment: ["FOO": "bar", "PATH": "/usr/bin:/bin"], directory: temp.url)
        #expect(await collect(process) == [temp.url.path, "bar", "unset"])
    }

    @Test(.timeLimit(.minutes(1)))
    func writesReachStdinAndClosingEndsIt() async throws {
        let process = try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], environment: [:], currentDirectory: URL(fileURLWithPath: "/")
        ))
        try process.write(Data("hello\n".utf8))
        process.closeInput()
        #expect(await collect(process) == ["hello"])
        #expect(await untilCancelled { await process.waitForExit() } == .exited(0))
        #expect(throws: ManagedProcessError.inputClosed) { try process.write(Data("late\n".utf8)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func writingToAnExitedChildFailsInsteadOfRaisingSIGPIPE() async throws {
        let process = try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], environment: [:], currentDirectory: URL(fileURLWithPath: "/")
        ))
        #expect(await untilCancelled { await process.waitForExit() } == .exited(0))
        #expect(throws: ManagedProcessError.writeFailed(errno: EPIPE)) { try process.write(Data("x\n".utf8)) }
    }

    @Test func missingExecutableFailsToSpawn() {
        #expect(throws: ManagedProcessError.spawnFailed(errno: ENOENT)) {
            try ManagedProcess.launch(ProcessConfiguration(
                executable: URL(fileURLWithPath: "/nonexistent/claude"), arguments: [], environment: [:], currentDirectory: URL(fileURLWithPath: "/")
            ))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func oversizedLinesAreDroppedNotBuffered() async throws {
        let process = try launch("echo 0123456789abcdef; echo ok", maxLineLength: 8)
        var outputs: [ProcessOutput] = []
        for await output in process.output { outputs.append(output) }
        #expect(outputs == [.oversizedLine(16), .line(Data("ok".utf8))])
    }

    @Test(.timeLimit(.minutes(1)))
    func aConsumerThatStopsReadingMakesTheChildWaitInsteadOfBufferingWithoutLimit() async throws {
        let highWater = 4096
        let process = try ManagedProcess.launch(
            ProcessConfiguration(executable: URL(fileURLWithPath: "/usr/bin/yes"), arguments: ["0123456789abcdef"], environment: [:], currentDirectory: URL(fileURLWithPath: "/")),
            outputHighWater: highWater
        )
        // On every exit: a test cancelled by its time limit that left `yes` running would have its reader thread spin
        // draining it for the rest of the run (#618).
        defer { await process.terminate(grace: .seconds(2)) }
        // Nothing reads; `yes` would produce gigabytes in this time if nothing pushed back.
        try await Task.sleep(for: .milliseconds(500))
        // The mark, plus the line that crossed it and the chunk being split when it was reached.
        #expect(process.bufferedOutputBytes < highWater + 128 * 1024)

        // Reading resumes the flow, losslessly and in order.
        var count = 0
        for await output in process.output {
            guard case let .line(data) = output else { continue }
            #expect(data == Data("0123456789abcdef".utf8))
            count += 1
            if count == 20_000 { break }
        }
        #expect(count == 20_000)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingTheConsumerLetsTheChildFinishWithoutAReader() async throws {
        let process = try ManagedProcess.launch(
            ProcessConfiguration(executable: Self.shell, arguments: ["-c", "yes | head -c 5000000; echo done"], environment: ["PATH": "/usr/bin:/bin"], currentDirectory: URL(fileURLWithPath: "/")),
            outputHighWater: 1024
        )
        // A consumer that reads one line, then is cancelled while waiting for more (as a runner's reader is when it gives up).
        // `continue`, not `break`: the cancelled `next()` is what ends the stream (a `break` only drops the iterator).
        let consumer = Task { for await _ in process.output { do { try await Task.sleep(for: .seconds(60)) } catch { continue } } }
        try await Task.sleep(for: .milliseconds(200))
        consumer.cancel()
        await untilCancelled(consumer)
        // Cancelling the stream dropped what was queued and unblocked the reader, which now drains the pipe; the child can finish.
        #expect(await untilCancelled { await process.waitForExit() } == .exited(0))
    }

    @Test(.timeLimit(.minutes(1)))
    func terminateReachesTheWholeProcessGroup() async throws {
        let process = try launch("sleep 60 & echo $!; wait")
        var lines = process.output.makeAsyncIterator()
        guard case let .line(data)? = await lines.next(), let child = pid_t(String(decoding: data, as: UTF8.self)) else {
            Issue.record("expected the background pid"); return
        }
        #expect(await process.terminate(grace: .seconds(2)) == .signaled(SIGTERM))
        var gone = false
        for _ in 0 ..< 100 {
            if kill(child, 0) != 0, errno == ESRCH {
                gone = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(gone)
    }

    @Test(.timeLimit(.minutes(1)))
    func terminateEscalatesToKill() async throws {
        let process = try launch(#"trap "" TERM; echo ready; while :; do sleep 0.1; done"#)
        var lines = process.output.makeAsyncIterator()
        _ = await lines.next()
        #expect(await process.terminate(grace: .milliseconds(300)) == .signaled(SIGKILL))
    }

    @Test(.timeLimit(.minutes(1)))
    func signalsTheDaemonIgnoresAreDefaultInTheChild() async throws {
        // percolatord ignores SIGTERM; a child inheriting that would only die to SIGKILL.
        let previous = signal(SIGTERM, SIG_IGN)
        defer { signal(SIGTERM, previous) }
        let process = try launch("sleep 60 & echo ready; wait")
        var lines = process.output.makeAsyncIterator()
        _ = await lines.next()
        #expect(await process.terminate(grace: .seconds(5)) == .signaled(SIGTERM))
    }

    func waitUntilGone(_ pid: pid_t) async throws -> Bool {
        for _ in 0 ..< 150 {
            if kill(pid, 0) != 0, errno == ESRCH { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test(.timeLimit(.minutes(1)))
    func terminateDoesNotHangBehindABlockedWriter() async throws {
        // The whole group ignores SIGTERM and never reads stdin, so the child is still alive (its stdin's read end open)
        // when `terminate` closes our end: the writer can only see `inputClosed`, never EPIPE from a dead child.
        let process = try launch(#"trap "" TERM; echo ready; while :; do sleep 0.1; done"#)
        var lines = process.output.makeAsyncIterator()
        _ = await lines.next()
        let writer = Task.detached { () -> ManagedProcessError? in
            do {
                try process.write(Data(repeating: 0x61, count: 1 << 20))
                return nil
            } catch {
                return error as? ManagedProcessError
            }
        }
        try await Task.sleep(for: .milliseconds(300)) // let the writer fill the pipe and block (it fails the same way if not yet)
        let started = ContinuousClock.now
        #expect(await process.terminate(grace: .milliseconds(500)) == .signaled(SIGKILL))
        #expect(ContinuousClock.now - started < TestTiming.prompt)
        #expect(await writer.value == .inputClosed)
    }

    @Test(.timeLimit(.minutes(1)))
    func terminateKillsMembersIgnoringTermAfterTheLeaderExited() async throws {
        // The member prints its own pid once its trap is installed (#775): `$!` from the parent came before the trap.
        let process = try launch(#"sh -c 'trap "" TERM; echo $$; sleep 60' &"#)
        var lines = process.output.makeAsyncIterator()
        guard case let .line(data)? = await lines.next(), let member = pid_t(String(decoding: data, as: UTF8.self)) else {
            Issue.record("expected the member pid"); return
        }
        #expect(await untilCancelled { await process.waitForExit() } == .exited(0))
        #expect(kill(member, 0) == 0)
        await process.terminate(grace: .milliseconds(300))
        #expect(try await waitUntilGone(member))
    }

    @Test(.timeLimit(.minutes(1)))
    func terminateKillsMembersIgnoringTermWhileTheLeaderDiesToIt() async throws {
        let process = try launch(#"sh -c 'trap "" TERM; echo $$; sleep 60' & wait"#)
        var lines = process.output.makeAsyncIterator()
        guard case let .line(data)? = await lines.next(), let member = pid_t(String(decoding: data, as: UTF8.self)) else {
            Issue.record("expected the member pid"); return
        }
        #expect(await process.terminate(grace: .milliseconds(300)) == .signaled(SIGTERM))
        #expect(try await waitUntilGone(member))
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelledTerminateStillEscalatesToKill() async throws {
        let process = try launch(#"trap "" TERM; echo ready; while :; do sleep 0.1; done"#)
        var lines = process.output.makeAsyncIterator()
        _ = await lines.next()
        // Cancelling skips the grace: a grace far past the time limit means a cancel that didn't skip it ends the test as a
        // time-limit failure (no wall-clock bound to trip on a loaded machine, #461).
        defer { process.group.signal(SIGKILL) } // a no-op once the group is gone
        let task = Task { await process.terminate(grace: .seconds(3600)) }
        task.cancel()
        #expect(await untilCancelled(task) == .signaled(SIGKILL))
    }

    @Test(.timeLimit(.minutes(1)))
    func aChildFloodingStderrIsDrainedAndStillExits() async throws {
        // 4 MiB of stderr, far past the pipe's buffer: without a reader the child would block on write forever.
        let process = try launch(#"head -c 4194304 /dev/zero | tr '\0' e >&2; echo >&2; echo END >&2; echo done"#)
        #expect(await collect(process) == ["done"])
        #expect(await untilCancelled { await process.waitForExit() } == .exited(0))
        // Only the tail is kept, and it runs to the very end of the stream.
        #expect(process.stderrText.utf8.count == ManagedProcess.stderrTailLength)
        #expect(process.stderrText.hasSuffix("eee\nEND\n"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ProcessGroupRegistryTests {
    private func launch(_ script: String, registry: ProcessGroupRegistry) throws -> ManagedProcess {
        try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
            currentDirectory: URL(fileURLWithPath: "/")
        ), registry: registry)
    }

    @Test(.timeLimit(.minutes(1)))
    func killAllKillsEveryLiveGroupIncludingChildren() async throws {
        let registry = ProcessGroupRegistry()
        let first = try launch("sleep 60 & sleep 60", registry: registry)
        let second = try launch("sleep 60", registry: registry)
        #expect(registry.live == [first.pid, second.pid])
        #expect(Set(registry.killAll()) == [first.pid, second.pid])
        #expect(await first.waitForExit() == .signaled(SIGKILL))
        #expect(await second.waitForExit() == .signaled(SIGKILL))
        #expect(registry.live.isEmpty)
    }

    /// The leader exits while a member is still alive: the group is unregistered once that member goes too, without a
    /// heartbeat or a signal (a leader reaped with the group not yet empty used to leave the entry behind for good).
    @Test(.timeLimit(.minutes(1)))
    func aGroupWhoseLastMemberOutlivesTheLeaderIsUnregisteredWhenItEmpties() async throws {
        let registry = ProcessGroupRegistry()
        let process = try launch("sleep 1 >/dev/null 2>&1 & exit 0", registry: registry)
        _ = await process.waitForExit()
        #expect(await TerminalProbe.eventually(timeout: .seconds(10)) { registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aGroupIsUnregisteredOnceItsGoneAndNeverSignalledAgain() async throws {
        let registry = ProcessGroupRegistry()
        let process = try launch("exit 0", registry: registry)
        _ = await process.waitForExit()
        for _ in 0 ..< 200 where !registry.live.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(registry.live.isEmpty)
        // A registered group the probe reports empty (its id may be reused) is skipped, not killed.
        registry.register(424_242)
        let calls = Mutex<[Int32]>([])
        let killed = registry.killAll { _, signal in
            calls.withLock { $0.append(signal) }
            errno = ESRCH
            return -1
        }
        #expect(killed.isEmpty)
        #expect(calls.withLock { $0 } == [0])
    }
}
