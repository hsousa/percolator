import Darwin
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// A descriptor as first seen. Its open file description is marked (`F_SETNOSIGPIPE`, harmless on a pty) and its pty
/// name recorded, so a number that a test running in parallel has since reused for another pty, or anything else
/// (a recycled pty name included: the new description is unmarked), counts as "ours is closed".
private struct Seen: Sendable {
    let fd: Int32
    let name: String?

    init(_ fd: Int32) {
        self.fd = fd
        name = Self.name(of: fd)
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    }

    private static func name(of fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 128)
        if ioctl(fd, UInt(TIOCPTYGNAME), &buffer) == 0 { return "master:" + String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        if ttyname_r(fd, &buffer, buffer.count) == 0 { return "slave:" + String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        return nil
    }

    var isClosed: Bool {
        fcntl(fd, F_GETNOSIGPIPE) != 1 || Self.name(of: fd) != name
    }
}

private struct Injected: Error {}

/// Launches on a dedicated thread. `launch` waits on `SpawnGate`, and a test blocking a cooperative-pool thread there can
/// (with enough tests in flight) starve the dispatch queue the gate tests release from.
private func launchPTY(_ configuration: PTYConfiguration, registry: ProcessGroupRegistry = ProcessGroupRegistry(), onDescriptors: (@Sendable ([Int32]) throws -> Void)? = nil, drainGrace: Duration = PTYProcess.defaultDrainGrace, onOutput: @escaping @Sendable (Data) -> Void) async throws -> PTYProcess {
    try await withCheckedThrowingContinuation { continuation in
        Thread.detachNewThread {
            continuation.resume(with: Result { try PTYProcess.launch(configuration, registry: registry, onDescriptors: onDescriptors, drainGrace: drainGrace, onOutput: onOutput) })
        }
    }
}

/// The kernel's view of `pid`: its controlling terminal's device (`NODEV` if none) and that terminal's foreground group.
private func controllingTerminal(of pid: pid_t) -> (device: UInt32, foreground: UInt32)? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return (info.e_tdev, info.e_tpgid)
}

/// The descriptors `pid` has open, by number.
private func openDescriptors(of pid: pid_t) -> [Int32] {
    let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard needed > 0 else { return [] }
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / MemoryLayout<proc_fdinfo>.size + 8)
    let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.size))
    guard bytes > 0 else { return [] }
    return fds.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.size).map(\.proc_fd).sorted()
}

/// An interactive `zsh -f` in a temp directory (no dotfiles), which does job control on a controlling terminal: a
/// command it runs is a foreground job in a process group of its own. `script` is written there as `job.zsh`.
private struct InteractiveShell {
    let dir: TempDir
    let probe = TerminalProbe()
    let process: PTYProcess

    init(script: String) async throws {
        dir = try TempDir()
        try script.write(to: dir.url.appending(path: "job.zsh"), atomically: true, encoding: .utf8)
        process = try await launchPTY(
            PTYConfiguration(
                executable: URL(fileURLWithPath: "/bin/zsh"), arguments: ["-f", "-i"],
                environment: ["PATH": "/usr/bin:/bin", "HOME": dir.url.path, "TERM": "xterm"],
                currentDirectory: dir.url, size: PTYSize(cols: 80, rows: 24)
            ),
            onOutput: probe.sink
        )
    }

    /// Runs `job.zsh` as a foreground job and waits for it to print `JOB-42:<pid>:` (the typed command's echo can't
    /// match: it has no `42`); returns that pid.
    func startJob() async throws -> pid_t {
        #expect(process.send(Data("/bin/zsh -f job.zsh\n".utf8)))
        await probe.waitFor("JOB-42:")
        _ = await TerminalProbe.eventually { probe.transcript.range(of: #"JOB-42:\d+:"#, options: .regularExpression) != nil }
        let match = try #require(probe.transcript.range(of: #"JOB-42:\d+:"#, options: .regularExpression))
        return try #require(pid_t(probe.transcript[match].dropFirst("JOB-42:".count).dropLast()))
    }

    func cleanUp() async {
        await process.terminate(grace: .milliseconds(200))
        dir.remove()
    }
}

/// Byte counter for output callbacks.
private final class Counter: Sendable {
    private let total = Mutex(0)
    func add(_ count: Int) { total.withLock { $0 += count } }
    var value: Int { total.withLock { $0 } }
}

@Suite(.timeLimit(.minutes(1))) struct PTYProcessTests {
    private struct Harness {
        let dir: TempDir
        let shell: FakeShell
        let probe: TerminalProbe
        let registry: ProcessGroupRegistry
        let process: PTYProcess

        private init(dir: TempDir, shell: FakeShell, registry: ProcessGroupRegistry, probe: TerminalProbe, process: PTYProcess) {
            (self.dir, self.shell, self.registry, self.probe, self.process) = (dir, shell, registry, probe, process)
        }

        static func make(ignoreTerm: Bool = false, size: PTYSize = PTYSize(cols: 100, rows: 30), arguments: [String] = ["-l", "-i"], environment: [String: String] = ["PATH": "/usr/bin:/bin", "GREETING": "hello"], drainGrace: Duration = PTYProcess.defaultDrainGrace) async throws -> Harness {
            let dir = try TempDir()
            let shell = try FakeShell(directory: dir.url, ignoreTerm: ignoreTerm)
            let configuration = PTYConfiguration(executable: shell.executable, arguments: arguments, environment: environment, currentDirectory: dir.url, size: size)
            let probe = TerminalProbe()
            let registry = ProcessGroupRegistry()
            let process = try await launchPTY(configuration, registry: registry, drainGrace: drainGrace, onOutput: probe.sink)
            return Harness(dir: dir, shell: shell, registry: registry, probe: probe, process: process)
        }

        func command(_ text: String) {
            #expect(process.send(Data((text + "\n").utf8)))
        }

        func cleanUp() async {
            await process.terminate(grace: .milliseconds(200))
            if let text = try? String(contentsOf: shell.holderPIDFile, encoding: .utf8), let pid = pid_t(text) { kill(pid, SIGKILL) }
            dir.remove()
        }
    }

    @Test func outputArrivesInOrderReadyFirst() async throws {
        let h = try await Harness.make()
        await h.probe.waitFor("READY")
        h.command("echo hi")
        await h.probe.waitFor("hi\r\n")
        await h.cleanUp()
    }

    @Test func shellArgumentsAndEnvironmentArePassedThrough() async throws {
        let h = try await Harness.make(arguments: ["-c", "ls -l"])
        await h.probe.waitFor("RUN:ls -l")
        await h.probe.waitFor("READY")
        h.command("env GREETING")
        await h.probe.waitFor("hello\r\n")
        await h.cleanUp()
    }

    @Test func childHasAControllingTerminal() async throws {
        let h = try await Harness.make()
        await h.probe.waitFor("READY")
        h.command("ctty")
        // `/dev/tty` opens only for a process with a controlling terminal (`CTTY:no` otherwise).
        await h.probe.waitFor("CTTY:yes")
        await h.cleanUp()
    }

    /// The kernel agrees: the controlling terminal is this pty's slave, and the child's group is its foreground group.
    /// A program spawned directly (a hand-off's `claude`) gets one too, and no descriptor beyond stdio (the helper's
    /// status pipe is close-on-exec).
    @Test func aDirectProgramHasThePTYAsControllingTerminalAndOnlyStdio() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let slaveDevice = Mutex<UInt32?>(nil)
        let process = try await launchPTY(
            PTYConfiguration(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], environment: [:], currentDirectory: dir.url, size: PTYSize(cols: 80, rows: 24)),
            onDescriptors: { fds in
                var info = stat()
                if fstat(fds[1], &info) == 0 { slaveDevice.withLock { $0 = UInt32(bitPattern: info.st_rdev) } }
            },
            onOutput: { _ in }
        )
        let device = try #require(slaveDevice.withLock { $0 })
        // The helper has exec'd by the time `launch` returns, so this is `sleep` itself.
        let terminal = try #require(controllingTerminal(of: process.pid))
        #expect(terminal.device == device)
        #expect(terminal.foreground == UInt32(process.pid))
        // `launch` returns at the exec; dyld may still hold the program's image or volume open for a moment (2 in 500
        // fresh `/bin/sleep`s showed `/bin/sleep`, `/` or the OS cryptex as fd 3+, #588). A leaked descriptor never goes.
        let pid = process.pid
        #expect(await TerminalProbe.eventually { openDescriptors(of: pid) == [0, 1, 2] }, "\(openDescriptors(of: pid))")
        await process.terminate(grace: .milliseconds(200))
    }

    @Test func controlCInterruptsTheForegroundJobAndNotTheShell() async throws {
        let shell = try await InteractiveShell(script: """
        trap 'print -r -- INT-$((6*7)); exit 0' INT
        print -r -- JOB-$((6*7)):$$:
        while :; do sleep 0.05; done
        """)
        let job = try await shell.startJob()
        // Job control: the job is a group of its own, the terminal's foreground group.
        #expect(getpgid(job) == job)
        #expect(getpgid(job) != shell.process.pid)
        #expect(await TerminalProbe.eventually { controllingTerminal(of: shell.process.pid)?.foreground == UInt32(job) })
        #expect(shell.process.send(Data([0x03])))
        await shell.probe.waitFor("INT-42")
        // The shell was not interrupted: it is back at its prompt and runs the next command.
        #expect(shell.process.send(Data("print -r -- ALIVE-$((6*7))\n".utf8)))
        await shell.probe.waitFor("ALIVE-42")
        await shell.cleanUp()
    }

    @Test func childIsItsOwnSessionAndGroupLeader() async throws {
        let h = try await Harness.make()
        await h.probe.waitFor("READY")
        h.command("pid")
        await h.probe.waitFor("\(h.process.pid)\r\n")
        #expect(getpgid(h.process.pid) == h.process.pid)
        #expect(getsid(h.process.pid) == h.process.pid)
        await h.cleanUp()
    }

    @Test func resizeChangesTheWindow() async throws {
        let h = try await Harness.make()
        await h.probe.waitFor("READY")
        h.command("size")
        await h.probe.waitFor("30 100\r\n")
        try h.process.resize(PTYSize(cols: 80, rows: 24))
        h.command("size")
        await h.probe.waitFor("24 80\r\n")
        await h.cleanUp()
    }

    /// A program started directly as the terminal's process (a hand-off's `claude`) learns its new size only from
    /// SIGWINCH, which the kernel sends its group as the terminal's foreground group (`resize` sends nothing itself).
    @Test func resizeSendsSIGWINCHToADirectProgram() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let script = "trap 'print -r WINCH $(stty size)' WINCH; print -r READY; while :; do sleep 0.05; done"
        let configuration = PTYConfiguration(
            executable: URL(fileURLWithPath: "/bin/zsh"), arguments: ["-f", "-c", script], environment: ["PATH": "/usr/bin:/bin"],
            currentDirectory: dir.url, size: PTYSize(cols: 80, rows: 24)
        )
        let probe = TerminalProbe()
        let process = try await launchPTY(configuration, onOutput: probe.sink)
        await probe.waitFor("READY")
        try process.resize(PTYSize(cols: 120, rows: 15))
        await probe.waitFor("WINCH 15 120")
        await process.terminate(grace: .milliseconds(200))
    }

    /// The kernel, not `resize`, signals: a shell's foreground job (its own group, which `resize` never names) gets it.
    @Test func resizeSendsSIGWINCHToTheForegroundJob() async throws {
        let shell = try await InteractiveShell(script: """
        trap 'print -r -- WINCH-$((6*7)) $(stty size)' WINCH
        print -r -- JOB-$((6*7)):$$:
        while :; do sleep 0.05; done
        """)
        let job = try await shell.startJob()
        #expect(getpgid(job) != shell.process.pid)
        #expect(await TerminalProbe.eventually { controllingTerminal(of: shell.process.pid)?.foreground == UInt32(job) })
        try shell.process.resize(PTYSize(cols: 120, rows: 15))
        await shell.probe.waitFor("WINCH-42 15 120")
        await shell.cleanUp()
    }

    @Test func resizeAfterExitThrows() async throws {
        let h = try await Harness.make()
        await h.probe.waitFor("READY")
        h.command("exit 0")
        _ = await h.process.waitForExit()
        #expect(throws: ManagedProcessError.self) { try h.process.resize(PTYSize(cols: 10, rows: 10)) }
        await h.cleanUp()
    }

    @Test func inputKeepsItsOrderAndIntegrity() async throws {
        let h = try await Harness.make()
        await h.probe.waitFor("READY")
        var batch = ""
        for n in 0 ..< 200 {
            batch += "echo N\(n)x\n"
            if n % 37 == 36 || n == 199 {
                #expect(h.process.send(Data(batch.utf8)))
                batch = ""
            }
        }
        for n in 0 ..< 200 { await h.probe.waitFor("N\(n)x\r\n") }
        await h.cleanUp()
    }

    @Test func pendingInputIsBoundedExactly() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let configuration = PTYConfiguration(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], environment: [:], currentDirectory: dir.url, size: PTYSize(cols: 80, rows: 24))
        let max = PTYProcess.maxPendingInput
        // One more than the bound is refused on a fresh process, and nothing is queued.
        let fresh = try await launchPTY(configuration, onOutput: { _ in })
        fresh.setWriterPaused(true)
        #expect(!fresh.send(Data(count: max + 1)))
        #expect(fresh.pendingInputCount == 0)
        // Exactly the bound is accepted, one more byte is not, and the refusal queues nothing.
        #expect(fresh.send(Data(count: max)))
        #expect(fresh.pendingInputCount == max)
        #expect(!fresh.send(Data([0x61])))
        #expect(fresh.pendingInputCount == max)
        await fresh.terminate(grace: .milliseconds(200))
        // A smaller send is accepted.
        let other = try await launchPTY(configuration, onOutput: { _ in })
        other.setWriterPaused(true)
        #expect(other.send(Data(count: max - 1)))
        #expect(other.send(Data([0x61])))
        #expect(!other.send(Data([0x61])))
        await other.terminate(grace: .milliseconds(200))
    }

    @Test func largeOutputAllArrivesThroughASlowCallback() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let shell = try FakeShell(directory: dir.url)
        let probe = TerminalProbe()
        let counter = Counter()
        let sink = probe.sink
        let process = try await launchPTY(PTYConfiguration(executable: shell.executable, arguments: [], environment: ["PATH": "/usr/bin:/bin"], currentDirectory: dir.url, size: PTYSize(cols: 100, rows: 30)), registry: ProcessGroupRegistry(), onOutput: {
            counter.add($0.count)
            sink($0)
            Thread.sleep(forTimeInterval: 0.001)
        })
        await probe.waitFor("READY")
        #expect(process.send(Data("spew 20000\nexit 0\n".utf8)))
        #expect(await process.waitForExit() == .exited(0))
        // READY\r\n plus 20000 lines of 64 characters and CRLF.
        #expect(counter.value == 7 + 20000 * 66)
    }

    @Test func exitDeliversEveryByteBeforeWaitForExitReturns() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let shell = try FakeShell(directory: dir.url)
        let probe = TerminalProbe()
        let counter = Counter()
        let sink = probe.sink
        let process = try await launchPTY(PTYConfiguration(executable: shell.executable, arguments: [], environment: ["PATH": "/usr/bin:/bin"], currentDirectory: dir.url, size: PTYSize(cols: 100, rows: 30)), registry: ProcessGroupRegistry(), onOutput: {
            counter.add($0.count)
            sink($0)
        })
        await probe.waitFor("READY")
        #expect(process.send(Data("spew 2000\nexit 7\n".utf8)))
        #expect(await process.waitForExit() == .exited(7))
        #expect(counter.value == 7 + 2000 * 66)
        #expect(process.termination == .exited(7))
    }

    @Test func terminateKillsAChildIgnoringTermAndItsGroup() async throws {
        let h = try await Harness.make(ignoreTerm: true)
        await h.probe.waitFor("READY")
        h.command("member")
        await h.probe.waitFor("MEMBER:")
        // Wait until the shell has finished the command, so the member exists before we terminate.
        h.command("echo done")
        await h.probe.waitFor("done")
        #expect(h.registry.live == [h.process.pid])
        let result = await h.process.terminate(grace: .milliseconds(300))
        #expect(result == .signaled(SIGKILL))
        // The whole group is gone, including the sleep that stayed in it.
        #expect(await TerminalProbe.eventually { kill(-h.process.pid, 0) != 0 && errno == ESRCH })
        #expect(await TerminalProbe.eventually { h.registry.live.isEmpty })
        h.dir.remove()
    }

    @Test func terminateStopsAWellBehavedChildWithTerm() async throws {
        let h = try await Harness.make()
        await h.probe.waitFor("READY")
        let started = ContinuousClock.now
        let result = await h.process.terminate(grace: TestTiming.beyondTheTimeLimit)
        // terminate sends SIGHUP then SIGTERM back-to-back. Non-interactive zsh dies from SIGTERM (signaled 15), or from SIGHUP
        // first and reports exit 1 (SIGHUP alone), or exit(128+n) from its own handler. The large grace means KILL escalation fails this.
        let accepted: [Termination] = [.signaled(SIGTERM), .signaled(SIGHUP), .exited(1), .exited(128 + SIGTERM), .exited(128 + SIGHUP)]
        #expect(accepted.contains(result), "result \(result)")
        #expect(ContinuousClock.now - started < TestTiming.prompt)
        h.dir.remove()
    }

    @Test func escapedHolderDoesNotBlockWaitForExit() async throws {
        // A grace far above the bound below: only actually waiting it out fails the test.
        let h = try await Harness.make(drainGrace: TestTiming.beyondTheTimeLimit)
        await h.probe.waitFor("READY")
        h.command("holder")
        #expect(await TerminalProbe.eventually { FileManager.default.fileExists(atPath: h.shell.holderPIDFile.path) })
        h.command("exit 0")
        let started = ContinuousClock.now
        let result = await h.process.waitForExit()
        let elapsed = ContinuousClock.now - started
        #expect(result == .exited(0))
        // The escaped sleep keeps the slave open, so output never reaches EOF. The reader's idle check (leader reaped, group
        // empty) must end the drain within a few polls; without it only the (injected, 600 s) grace would.
        #expect(elapsed < TestTiming.prompt, "elapsed \(elapsed)")
        // The escaped child really holds the slave: the pty is still referenced by it, so it is alive until cleanup.
        let holder = (try? String(contentsOf: h.shell.holderPIDFile, encoding: .utf8)).flatMap { pid_t($0) }
        #expect(holder.map { kill($0, 0) == 0 } == true)
        await h.cleanUp()
    }

    @Test func sendAfterExitIsRefusedAndTheWriterThreadEnds() async throws {
        let h = try await Harness.make()
        await h.probe.waitFor("READY")
        h.command("exit 3")
        #expect(await h.process.waitForExit() == .exited(3))
        #expect(!h.process.send(Data("echo late\n".utf8)))
        #expect(await TerminalProbe.eventually { h.process.isWriterFinished })
        await h.cleanUp()
    }

    @Test func registersTheGroupAtLaunchAndUnregistersAfterExit() async throws {
        let h = try await Harness.make()
        await h.probe.waitFor("READY")
        #expect(h.registry.live == [h.process.pid])
        h.command("exit 0")
        _ = await h.process.waitForExit()
        #expect(h.registry.live.isEmpty)
        await h.cleanUp()
    }
}

/// Serialised so descriptor numbers aren't reused by tests in this suite between a close and the check.
@Suite(.serialized, .timeLimit(.minutes(1))) struct PTYSpawnHardeningTests {
    private static func configuration(directory: URL, executable: URL = URL(fileURLWithPath: "/bin/sh")) -> PTYConfiguration {
        PTYConfiguration(executable: executable, arguments: ["-c", "true"], environment: [:], currentDirectory: directory, size: PTYSize(cols: 80, rows: 24))
    }

    @Test func missingDirectoryThrowsAndClosesBothDescriptors() async {
        let reported = Mutex<[Seen]>([])
        do {
            _ = try await launchPTY(Self.configuration(directory: URL(fileURLWithPath: "/nonexistent-percolator-dir")), registry: ProcessGroupRegistry(), onDescriptors: { fds in reported.withLock { $0 = fds.map(Seen.init) } }, onOutput: { _ in })
            Issue.record("launch should have failed")
        } catch {
            #expect(error as? ManagedProcessError == .spawnFailed(errno: ENOENT))
        }
        let fds = reported.withLock { $0 }
        #expect(fds.count == 2)
        #expect(fds.allSatisfy { $0.isClosed })
    }

    @Test func missingHelperThrowsBeforeOpeningAnything() async {
        let reported = Mutex(false)
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PTYProcess, any Error>) in
                Thread.detachNewThread {
                    continuation.resume(with: Result {
                        try PTYProcess.launch(Self.configuration(directory: URL(fileURLWithPath: "/")), registry: ProcessGroupRegistry(), helper: nil, onDescriptors: { _ in reported.withLock { $0 = true } }, onOutput: { _ in })
                    })
                }
            }
            Issue.record("launch should have failed")
        } catch {
            #expect(error as? ManagedProcessError == .spawnHelperMissing)
        }
        #expect(!reported.withLock { $0 })
    }

    @Test func theHelperIsFoundNextToTheTestBundle() {
        #expect(PTYSpawnHelper.url?.lastPathComponent == PTYSpawnHelper.name)
    }

    @Test func missingExecutableThrowsAndClosesBothDescriptors() async {
        let reported = Mutex<[Seen]>([])
        do {
            _ = try await launchPTY(Self.configuration(directory: URL(fileURLWithPath: "/"), executable: URL(fileURLWithPath: "/nonexistent/percolator-binary")), registry: ProcessGroupRegistry(), onDescriptors: { fds in reported.withLock { $0 = fds.map(Seen.init) } }, onOutput: { _ in })
            Issue.record("launch should have failed")
        } catch {
            #expect(error as? ManagedProcessError == .spawnFailed(errno: ENOENT))
        }
        #expect(reported.withLock { $0 }.count == 2)
        #expect(reported.withLock { $0 }.allSatisfy { $0.name != nil }, "both ends must be identifiable for the closed check")
        #expect(reported.withLock { $0 }.allSatisfy { $0.isClosed })
    }

    @Test func failureWhileConfiguringClosesBothDescriptors() async {
        let reported = Mutex<[Seen]>([])
        do {
            _ = try await launchPTY(Self.configuration(directory: URL(fileURLWithPath: "/")), registry: ProcessGroupRegistry(), onDescriptors: { fds in
                reported.withLock { $0 = fds.map(Seen.init) }
                throw Injected()
            }, onOutput: { _ in })
            Issue.record("launch should have failed")
        } catch {
            #expect(error is Injected)
        }
        #expect(reported.withLock { $0 }.count == 2)
        #expect(reported.withLock { $0 }.allSatisfy { $0.isClosed })
    }

    @Test func bothDescriptorsAreCloseOnExecWhenReported() async throws {
        let flags = Mutex<[Int32]>([])
        let process = try await launchPTY(Self.configuration(directory: URL(fileURLWithPath: "/")), registry: ProcessGroupRegistry(), onDescriptors: { fds in
            flags.withLock { $0 = fds.map { fcntl($0, F_GETFD) } }
        }, onOutput: { _ in })
        #expect(flags.withLock { $0 }.count == 2)
        #expect(flags.withLock { $0 }.allSatisfy { $0 >= 0 && $0 & FD_CLOEXEC != 0 })
        _ = process
    }

    @Test func successfulLaunchClosesBothDescriptorsOnceDone() async throws {
        let reported = Mutex<[Seen]>([])
        let process = try await launchPTY(Self.configuration(directory: URL(fileURLWithPath: "/")), registry: ProcessGroupRegistry(), onDescriptors: { fds in reported.withLock { $0 = fds.map(Seen.init) } }, onOutput: { _ in })
        _ = await process.waitForExit()
        let fds = reported.withLock { $0 }
        #expect(fds.count == 2)
        #expect(await TerminalProbe.eventually { fds.allSatisfy { $0.isClosed } })
    }

    /// A stand-in helper: a shell script given the real helper's argv (`$1` is the status descriptor). Needs no
    /// `SpawnGate` (#461): `FakeExecutable` writes through an `O_CLOEXEC` descriptor and closes it before linking, so no
    /// concurrent spawn can inherit a writable descriptor (ETXTBSY).
    private static func fakeHelper(_ body: String, in temp: TempDir) throws -> URL {
        let url = temp.url.appending(path: "fake-pty-helper")
        try FakeExecutable.install("#!/bin/sh\n\(body)\n", at: url)
        return url
    }

    /// Only a clean EOF after the helper's go-ahead (the program was exec'd) or a whole report counts: its usage exit (no
    /// go-ahead, then EOF) and a cut-off report are failures, not a terminal that exits at once.
    @Test(arguments: [
        "exit 64",
        "printf 'abc' >&\"$1\"; exit 127",
        "printf '+abc' >&\"$1\"; exit 127",
        "printf '+' >&\"$1\"; printf '12345678x' >&\"$1\"; exit 127",
    ])
    func aHelperThatNeitherExecsNorReportsCleanlyFailsTheLaunch(body: String) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let reported = Mutex<[Seen]>([])
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PTYProcess, any Error>) in
                Thread.detachNewThread {
                    continuation.resume(with: Result {
                        let helper = try Self.fakeHelper(body, in: temp)
                        return try PTYProcess.launch(
                            Self.configuration(directory: URL(fileURLWithPath: "/")), registry: ProcessGroupRegistry(), helper: helper,
                            onDescriptors: { fds in reported.withLock { $0 = fds.map(Seen.init) } }, onOutput: { _ in }
                        )
                    })
                }
            }
            Issue.record("launch should have failed")
        } catch {
            #expect(error as? ManagedProcessError == .spawnHelperFailed, "got \(error) for \(body)")
        }
        #expect(reported.withLock { $0 }.count == 2, "descriptors reported: \(reported.withLock { $0 }.count) for \(body)")
        #expect(reported.withLock { $0 }.allSatisfy { $0.isClosed }, "open after failure: \(reported.withLock { $0 }.filter { !$0.isClosed }.map(\.fd)) for \(body)")
    }
    /// A helper that holds the status pipe open past the exec timeout (with or without the go-ahead) fails as timed out, not
    /// as broken, and leaves nothing open. The timeout is the default's 30 s in production (#465); short here, since the
    /// helper never closes the pipe however long it is given.
    @Test(arguments: ["sleep 30", "printf '+' >&\"$1\"; sleep 30"])
    func aHelperThatHoldsThePipePastTheTimeoutFailsAsTimedOut(body: String) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let reported = Mutex<[Seen]>([])
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PTYProcess, any Error>) in
                Thread.detachNewThread {
                    continuation.resume(with: Result {
                        let helper = try Self.fakeHelper(body, in: temp)
                        return try PTYProcess.launch(
                            Self.configuration(directory: URL(fileURLWithPath: "/")), registry: ProcessGroupRegistry(), helper: helper,
                            onDescriptors: { fds in reported.withLock { $0 = fds.map(Seen.init) } },
                            execTimeout: .milliseconds(300), onOutput: { _ in }
                        )
                    })
                }
            }
            Issue.record("launch should have failed")
        } catch {
            #expect(error as? ManagedProcessError == .spawnHelperTimedOut, "got \(error) for \(body)")
        }
        #expect(reported.withLock { $0 }.count == 2)
        #expect(reported.withLock { $0 }.allSatisfy { $0.isClosed })
    }

    @Test func theExecTimeoutLeavesRoomForALoadedMachine() {
        #expect(PTYProcess.execTimeout >= .seconds(30))
    }
}
