import Foundation
import Testing
@testable import PercolatorCore

@Suite struct LineSplitterTests {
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

@Suite struct ManagedProcessTests {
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
        #expect(await process.waitForExit() == .exited(0))
        #expect(throws: ManagedProcessError.inputClosed) { try process.write(Data("late\n".utf8)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func writingToAnExitedChildFailsInsteadOfRaisingSIGPIPE() async throws {
        let process = try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], environment: [:], currentDirectory: URL(fileURLWithPath: "/")
        ))
        #expect(await process.waitForExit() == .exited(0))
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
        let process = try launch("sleep 60")
        let writer = Task.detached { () -> ManagedProcessError? in
            do {
                try process.write(Data(repeating: 0x61, count: 1 << 20))
                return nil
            } catch {
                return error as? ManagedProcessError
            }
        }
        try await Task.sleep(for: .milliseconds(300)) // let the writer fill the pipe and block
        let started = ContinuousClock.now
        #expect(await process.terminate(grace: .seconds(1)) == .signaled(SIGTERM))
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(await writer.value == .inputClosed)
    }

    @Test(.timeLimit(.minutes(1)))
    func terminateKillsMembersIgnoringTermAfterTheLeaderExited() async throws {
        let process = try launch(#"sh -c 'trap "" TERM; sleep 60' & echo $!"#)
        var lines = process.output.makeAsyncIterator()
        guard case let .line(data)? = await lines.next(), let member = pid_t(String(decoding: data, as: UTF8.self)) else {
            Issue.record("expected the member pid"); return
        }
        #expect(await process.waitForExit() == .exited(0))
        #expect(kill(member, 0) == 0)
        await process.terminate(grace: .milliseconds(300))
        #expect(try await waitUntilGone(member))
    }

    @Test(.timeLimit(.minutes(1)))
    func terminateKillsMembersIgnoringTermWhileTheLeaderDiesToIt() async throws {
        let process = try launch(#"sh -c 'trap "" TERM; sleep 60' & echo $!; wait"#)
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
        let task = Task { await process.terminate(grace: .seconds(30)) }
        task.cancel()
        #expect(await task.value == .signaled(SIGKILL))
    }
}
