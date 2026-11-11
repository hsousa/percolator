import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// No test judges real elapsed time (#402): a kill or cancel that doesn't work lets the command finish normally (no
/// `CommandTimedOut`/`CancellationError`) or outlive the time limit.
@Suite(.timeLimit(.minutes(1))) struct ProcessRunnerTests {
    private func step(
        exited: Bool = false, drained: Bool = false, ownGroup: Bool, timedOut: Bool, result: Int32
    ) -> (delivered: Bool, state: RunFlags.State, sent: [Int32]) {
        var state: RunFlags.State = (exited: exited, drained: drained, timedOut: false, cancelled: false)
        var sent: [Int32] = []
        let delivered = ProcessRunner.signal(&state, signal: SIGTERM, ownGroup: ownGroup, timedOut: timedOut) {
            sent.append($0)
            return result
        }
        return (delivered, state, sent)
    }

    @Test(arguments: [true, false])
    func aSignalThatReachesNothingRecordsNoTimeoutOrCancel(ownGroup: Bool) {
        let timeout = step(ownGroup: ownGroup, timedOut: true, result: -1)
        #expect(!timeout.delivered && !timeout.state.timedOut && !timeout.state.cancelled)
        let cancel = step(ownGroup: ownGroup, timedOut: false, result: -1)
        #expect(!cancel.delivered && !cancel.state.timedOut && !cancel.state.cancelled)
    }

    @Test(arguments: [true, false])
    func aDeliveredSignalRecordsTheTimeoutOrCancel(ownGroup: Bool) {
        let timeout = step(ownGroup: ownGroup, timedOut: true, result: 0)
        #expect(timeout.delivered && timeout.state.timedOut && !timeout.state.cancelled && timeout.sent == [SIGTERM])
        let cancel = step(ownGroup: ownGroup, timedOut: false, result: 0)
        #expect(cancel.delivered && cancel.state.cancelled && !cancel.state.timedOut)
    }

    @Test func anExitedAndDrainedGroupIsNeverSignalled() {
        let r = step(exited: true, drained: true, ownGroup: true, timedOut: true, result: 0)
        #expect(!r.delivered && r.sent.isEmpty && !r.state.timedOut)
    }

    @Test func anExitedGroupWithAnOpenPipeIsStillSignalled() {
        let r = step(exited: true, drained: false, ownGroup: true, timedOut: true, result: 0)
        #expect(r.delivered && r.sent == [SIGTERM] && r.state.timedOut)
    }

    @Test func anExitedPidIsNeverSignalledWithoutItsOwnGroup() {
        let r = step(exited: true, ownGroup: false, timedOut: true, result: 0)
        #expect(!r.delivered && r.sent.isEmpty && !r.state.timedOut)
    }

    @Test func runsWithAnExplicitEnvironment() async throws {
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/usr/bin/env"), arguments: [], currentDirectory: nil, environment: ["ONLY": "this"], timeout: nil
        )
        #expect(result.status == 0)
        #expect(result.stdout == "ONLY=this\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func killsACommandThatOutlivesItsTimeout() async throws {
        await #expect(throws: CommandTimedOut(timeout: .milliseconds(200))) {
            try await ProcessRunner().run(
                URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], currentDirectory: nil, environment: nil, timeout: .milliseconds(200)
            )
        }
    }

    @Test func aCommandWithinItsTimeoutCompletes() async throws {
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/echo"), arguments: ["hi"], currentDirectory: nil, environment: nil, timeout: .seconds(10)
        )
        #expect(result == CommandResult(status: 0, stdout: "hi\n", stderr: ""))
    }

    /// A grandchild holding the output pipe (`sleep … &`) used to keep `drain` blocked past the timeout: the timeout
    /// must take the whole process group down, so the run throws promptly and leaves no `sleep` behind.
    @Test(.timeLimit(.minutes(1)))
    func aTimeoutKillsAGrandchildHoldingThePipe() async throws {
        let marker = "31.\(Int.random(in: 100...999))"
        await #expect(throws: CommandTimedOut(timeout: .seconds(1))) {
            try await ProcessRunner().run(
                URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep \(marker) & wait"], currentDirectory: nil,
                environment: nil, timeout: .seconds(1)
            )
        }
        var survivor = true
        for _ in 0..<20 {
            let found = try await ProcessRunner().run(
                URL(fileURLWithPath: "/usr/bin/pgrep"), arguments: ["-f", "sleep \(marker)"], currentDirectory: nil
            )
            survivor = found.status == 0
            if !survivor { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!survivor)
    }

    /// A grandchild that ignores SIGTERM still goes with the SIGKILL that follows.
    @Test(.timeLimit(.minutes(1)))
    func aTimeoutKillsAGrandchildThatIgnoresSIGTERM() async throws {
        await #expect(throws: CommandTimedOut(timeout: .milliseconds(300))) {
            try await ProcessRunner().run(
                URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "(trap '' TERM; sleep 600) & wait"], currentDirectory: nil,
                environment: nil, timeout: .milliseconds(300)
            )
        }
    }

    /// The command itself exits at once and leaves a grandchild holding the pipe: the timeout must still take the
    /// group down (the leader being gone can't stop it).
    @Test(.timeLimit(.minutes(1)))
    func aTimeoutKillsAGrandchildWhoseParentAlreadyExited() async throws {
        let marker = "32.\(Int.random(in: 100...999))"
        await #expect(throws: CommandTimedOut(timeout: .seconds(1))) {
            try await ProcessRunner().run(
                URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep \(marker) &"], currentDirectory: nil,
                environment: nil, timeout: .seconds(1)
            )
        }
        let gone = await Self.eventuallyGone("sleep \(marker)")
        #expect(gone)
    }

    /// A command that finishes (not instantly) while its deadline is armed is a normal result, not a timeout. The deadline
    /// is generous: a loaded machine can take seconds to run `sh -c "sleep 0.6"` (#160).
    @Test(.timeLimit(.minutes(1)))
    func aCommandFinishingBeforeItsDeadlineIsNotTimedOut() async throws {
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 0.6; echo done"], currentDirectory: nil,
            environment: nil, timeout: .seconds(10)
        )
        #expect(result == CommandResult(status: 0, stdout: "done\n", stderr: ""))
    }

    /// Cancelling the awaiting task kills the command (and its group) instead of leaving it running to completion.
    @Test(.timeLimit(.minutes(1)))
    func cancellingTheTaskKillsTheCommandAndItsGroup() async throws {
        let marker = "33.\(Int.random(in: 100...999))"
        let task = Task {
            try await ProcessRunner().run(
                URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep \(marker) & wait"], currentDirectory: nil,
                environment: nil, timeout: nil
            )
        }
        try await Task.sleep(for: .milliseconds(500))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let gone = await Self.eventuallyGone("sleep \(marker)")
        #expect(gone)
    }

    /// A task cancelled before the command starts never runs it to completion.
    @Test(.timeLimit(.minutes(1)))
    func aTaskCancelledBeforeTheRunDoesNotWaitForTheCommand() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ProcessRunner().run(
                URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], currentDirectory: nil, environment: nil, timeout: nil
            )
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// A caller already cancelled never starts the command at all (it used to start, then be killed).
    @Test func aTaskCancelledBeforeTheRunNeverStartsTheCommand() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let marker = temp.url.appending(path: "ran")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ProcessRunner().run(
                URL(fileURLWithPath: "/usr/bin/touch"), arguments: [marker.path], currentDirectory: nil, environment: nil, timeout: nil
            )
        }
        await #expect(throws: CancellationError.self) { _ = try await untilCancelled(task) }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    /// `capture` keeps each stream's first `limit` bytes, flags the overflow, and still drains to EOF.
    @Test func captureCapsEachStream() async throws {
        let result = try await ProcessRunner().capture(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf abcdef; printf 0123456789 >&2"], currentDirectory: nil,
            environment: nil, timeout: nil, input: nil, outputLimit: 6, errorLimit: 4
        )
        #expect(result.status == 0)
        #expect(result.stdout == Data("abcdef".utf8) && !result.stdoutTruncated, "exactly the limit is not over it")
        #expect(result.stderr == Data("0123".utf8) && result.stderrTruncated)
    }

    /// A start failure surfaces as `LaunchFailed` from `capture`, and as the original error from `run`.
    @Test func aMissingExecutableFailsTheLaunch() async {
        let missing = URL(fileURLWithPath: "/nonexistent/tool")
        await #expect(throws: ProcessRunner.LaunchFailed.self) {
            _ = try await ProcessRunner().capture(missing, arguments: [], currentDirectory: nil, environment: nil, timeout: nil, input: nil)
        }
        await #expect {
            _ = try await ProcessRunner().run(missing, arguments: [], currentDirectory: nil)
        } throws: { !($0 is ProcessRunner.LaunchFailed) }
    }

    /// A command killed by a signal reads as 128 + n (the shell's convention), never as an exit status n: a git killed by
    /// SIGHUP reported `failed (1)`, which reads as git's own exit 1 (#504).
    @Test func aSignalDeathIsNotMistakenForAnExitStatus() async throws {
        let killed = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "kill -HUP $$"], currentDirectory: nil, environment: nil, timeout: nil
        )
        #expect(killed.status == 128 + SIGHUP)
        let exited = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exit 1"], currentDirectory: nil, environment: nil, timeout: nil
        )
        #expect(exited.status == 1)
    }

    /// A command that finishes on its own is a normal result even though cancellation support is installed.
    @Test func aCommandCompletesNormallyWhenNotCancelled() async throws {
        let result = try await Task {
            try await ProcessRunner().run(
                URL(fileURLWithPath: "/bin/echo"), arguments: ["ok"], currentDirectory: nil, environment: nil, timeout: nil
            )
        }.value
        #expect(result.stdout == "ok\n")
    }

    // The stdin tests pass no timeout (not their subject; a loaded machine took > 10 s to run `cat`, #359): the suite's
    // time limit bounds them (cancelling kills the command).
    @Test func feedsInputToTheCommandsStdin() async throws {
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/cat"), arguments: [], currentDirectory: nil, environment: nil, timeout: nil,
            input: Data("a\0b\0".utf8)
        )
        #expect(result == CommandResult(status: 0, stdout: "a\0b\0", stderr: ""))
    }

    @Test func aLargeInputDoesNotDeadlockOnThePipeBuffer() async throws {
        let big = Data(repeating: 0x61, count: 4 << 20)
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/cat"), arguments: [], currentDirectory: nil, environment: nil, timeout: nil,
            input: big
        )
        #expect(result.status == 0)
        #expect(result.stdout.utf8.count == big.count)
    }

    @Test func aCommandThatExitsBeforeReadingItsInputDoesNotKillTheCaller() async throws {
        // `true` never reads: the write hits a closed pipe and must fail quietly (EPIPE), not raise SIGPIPE.
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/usr/bin/true"), arguments: [], currentDirectory: nil, environment: nil, timeout: nil,
            input: Data(count: 1 << 20)
        )
        #expect(result.status == 0)
    }

    @Test func gitReadsCheckIgnorePathsFromStdin() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try "build/\n".write(to: repo.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        let output = try await Git().run(["check-ignore", "--stdin", "-z"], in: repo, input: Data("build/\0README.md\0".utf8))
        #expect(output == "build/\0")
    }

    @Test func aRunnerWithoutStdinSupportThrowsWhenGivenInput() async throws {
        let runner = NoInputRunner()
        await #expect(throws: CommandInputUnsupported.self) {
            try await runner.run(
                URL(fileURLWithPath: "/bin/cat"), arguments: [], currentDirectory: nil, environment: nil, timeout: nil,
                input: Data("x".utf8)
            )
        }
        let result = try await runner.run(
            URL(fileURLWithPath: "/bin/cat"), arguments: [], currentDirectory: nil, environment: nil, timeout: nil, input: nil
        )
        #expect(result.stdout == "plain")
    }

    @Test func theGatedRunnerForwardsInput() async throws {
        let base = InputRecordingRunner()
        let gated = PercolatorCore.GatedRunner(base: base, gate: GitGate(limit: 1))
        _ = try await gated.run(
            URL(fileURLWithPath: "/bin/cat"), arguments: [], currentDirectory: nil, environment: nil, timeout: nil,
            input: Data("fed".utf8)
        )
        #expect(base.inputs.withLock { $0 } == [Data("fed".utf8)])
    }

    private struct NoInputRunner: CommandRunning {
        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
        ) async throws -> CommandResult {
            CommandResult(status: 0, stdout: "plain", stderr: "")
        }
    }

    private final class InputRecordingRunner: CommandRunning {
        let inputs = Mutex<[Data?]>([])

        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
        ) async throws -> CommandResult {
            try await run(
                executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout,
                input: nil
            )
        }

        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
            input: Data?
        ) async throws -> CommandResult {
            inputs.withLock { $0.append(input) }
            return CommandResult(status: 0, stdout: "", stderr: "")
        }
    }

    private static func eventuallyGone(_ pattern: String) async -> Bool {
        for _ in 0..<20 {
            let found = try? await ProcessRunner().run(
                URL(fileURLWithPath: "/usr/bin/pgrep"), arguments: ["-f", pattern], currentDirectory: nil
            )
            if found?.status != 0 { return true }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
        }
        return false
    }
}
