import Darwin
import Foundation
import Synchronization

struct PTYSize: Equatable, Sendable {
    var cols: UInt16
    var rows: UInt16
}

struct PTYConfiguration: Equatable, Sendable {
    var executable: URL
    var arguments: [String]
    /// The child's entire environment; nothing is inherited from the daemon.
    var environment: [String: String]
    var currentDirectory: URL
    var size: PTYSize
}

/// A long-lived child attached to a pseudo-terminal: it is a session leader (so its process group id is its pid) with the
/// terminal as its stdio and its controlling terminal, so ^C sends SIGINT and a resize sends SIGWINCH to the foreground
/// job, as in any terminal emulator. It runs only through `posix_spawn` with an explicit environment and no inherited
/// descriptors. Short commands use `ProcessRunner`; agents use `ManagedProcess`.
///
/// macOS assigns a controlling terminal only through `TIOCSCTTY`, which `posix_spawn` can't issue, so what is spawned is
/// `percolator-pty-helper` (`PTYSpawnHelper`): it issues it, then execs the program in the same process (same pid, group
/// and session), with the same environment. A close-on-exec status pipe tells `launch` whether that exec happened, so a
/// missing or unrunnable program still fails `launch` with its errno.
///
/// Threads (dedicated, they block for the process's life): a reader (poll + non-blocking read of the master, in order,
/// into `onOutput`), a writer (drains the bounded input buffer) and the leader's reaper.
///
/// Master descriptor: lives in `master` (-1 once closed). Only the reader closes it, exactly once, under that lock; the
/// writer and `resize` use it only inside the lock with non-blocking calls, so they can never touch a closed or reused
/// descriptor, and nothing blocks while the lock is held.
final class PTYProcess: Sendable {
    static let maxPendingInput = 256 * 1024
    private static let readChunk = 64 * 1024
    /// After the leader exited and its group is empty, the reader stops after this much more output or time.
    static let finalDrainBytes = 2 * 1024 * 1024
    static let finalDrainTime: Duration = .seconds(1)
    /// How long `waitForExit` waits for output to drain after the child exits, when a stray holder keeps the slave open.
    private static let drainGrace: Duration = .seconds(2)

    private struct Input {
        var pending = Data()
        var closed = false
        /// Test seam: while set the writer leaves the queue alone.
        var writerPaused = false
    }

    let group: ProcessGroup
    var pid: pid_t { group.pid }
    var termination: Termination? { group.termination }

    private let master: Mutex<Int32>
    private let input = Mutex(Input())
    private let writerWake = DispatchSemaphore(value: 0)
    private let outputDrained = Mutex(false)
    private let writerFinished = Mutex(false)

    private init(group: ProcessGroup, master: Int32) {
        self.group = group
        self.master = Mutex(master)
    }

    /// Test seam: true once the writer thread has exited.
    var isWriterFinished: Bool { writerFinished.withLock { $0 } }

    // MARK: Launch

    private struct Descriptors {
        var master: Int32 = -1
        var slave: Int32 = -1
        var slavePath = ""
        /// The helper's status pipe (see `spawn`).
        var statusRead: Int32 = -1
        var statusWrite: Int32 = -1
        var pty: [Int32] { [master, slave] }
        var all: [Int32] { [master, slave, statusRead, statusWrite].filter { $0 >= 0 } }
    }

    /// Opens the pty and the helper's status pipe and configures them under `SpawnGate` (CLOEXEC on all, master
    /// non-blocking), so no concurrent spawn inherits the pipe's write end (which would hold back its EOF); closes whatever
    /// it opened if anything fails. `onDescriptors` (a test seam) is told the pty's descriptors once configured and may throw.
    private static func openPTY(size: PTYSize, onDescriptors: (([Int32]) throws -> Void)?) throws -> Descriptors {
        try SpawnGate.withLock {
            var fds = Descriptors()
            var window = winsize(ws_row: size.rows, ws_col: size.cols, ws_xpixel: 0, ws_ypixel: 0)
            try ManagedProcess.checkSystem(openpty(&fds.master, &fds.slave, nil, nil, &window))
            do {
                var status: [Int32] = [-1, -1]
                try ManagedProcess.checkSystem(pipe(&status))
                (fds.statusRead, fds.statusWrite) = (status[0], status[1])
                for fd in fds.all {
                    try ManagedProcess.checkSystem(fcntl(fd, F_SETFD, FD_CLOEXEC))
                }
                let flags = try ManagedProcess.checkSystem(fcntl(fds.master, F_GETFL))
                try ManagedProcess.checkSystem(fcntl(fds.master, F_SETFL, flags | O_NONBLOCK))
                var path = [CChar](repeating: 0, count: Int(PATH_MAX))
                let rc = ttyname_r(fds.slave, &path, path.count)
                try ManagedProcess.check(rc)
                fds.slavePath = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                try onDescriptors?(fds.pty)
            } catch {
                fds.all.forEach { close($0) }
                throw error
            }
            return fds
        }
    }

    // POSIX_SPAWN_SETSID is not imported on every SDK.
    private static let spawnSetSID: Int32 = 0x0400

    /// Spawns the helper, which execs `configuration`'s program; `launch` then waits for that exec (`awaitExec`).
    private static func spawn(_ configuration: PTYConfiguration, helper: URL, descriptors: Descriptors) throws -> pid_t {
        let slavePath = descriptors.slavePath
        var actions: posix_spawn_file_actions_t?
        try ManagedProcess.check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try ManagedProcess.check(posix_spawn_file_actions_addchdir(&actions, configuration.currentDirectory.path))
        // The terminal as stdio. On macOS this open doesn't make it the controlling terminal; the helper's `TIOCSCTTY` does.
        try ManagedProcess.check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, slavePath, O_RDWR, 0))
        try ManagedProcess.check(posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDOUT_FILENO))
        try ManagedProcess.check(posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDERR_FILENO))
        // The one other descriptor the helper gets (CLOEXEC_DEFAULT closes the rest); it marks it close-on-exec itself.
        try ManagedProcess.check(posix_spawn_file_actions_addinherit_np(&actions, descriptors.statusWrite))

        var attributes: posix_spawnattr_t?
        try ManagedProcess.check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        // SETSID makes the child a session and group leader (pgid == pid), so no SETPGROUP.
        try ManagedProcess.check(posix_spawnattr_setflags(&attributes, Int16(spawnSetSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT)))
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in ManagedProcess.resetSignals { sigaddset(&defaults, signal) }
        try ManagedProcess.check(posix_spawnattr_setsigdefault(&attributes, &defaults))
        var mask = sigset_t()
        sigemptyset(&mask)
        try ManagedProcess.check(posix_spawnattr_setsigmask(&attributes, &mask))

        // The helper's argv: the status descriptor, the program, then the program's own argv (argv[0] included).
        let program = [configuration.executable.path] + configuration.arguments
        let argv = ([helper.path, String(descriptors.statusWrite), configuration.executable.path] + program).map { strdup($0) } + [nil]
        let envp = configuration.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        try ManagedProcess.check(posix_spawn(&pid, helper.path, &actions, &attributes, argv, envp))
        return pid
    }

    /// How long `launch` waits for the helper to exec the program before assuming it did (it does nothing that blocks
    /// first, so this only bounds a stray holder of the pipe's write end).
    private static let execTimeout: Duration = .seconds(5)

    /// Reads the helper's status pipe until EOF (the program was exec'd) or its report (step and errno, see the helper's
    /// main.swift). Nil means exec'd (or `execTimeout` passed).
    private static func awaitExec(statusFD: Int32) -> (step: Int32, code: Int32)? {
        var report: (step: Int32, code: Int32) = (0, 0)
        let deadline = ContinuousClock.now + execTimeout
        let received = withUnsafeMutableBytes(of: &report) { buffer -> Int in
            var received = 0
            while received < buffer.count {
                let left = deadline - ContinuousClock.now
                guard left > .zero else { break }
                var pollFD = pollfd(fd: statusFD, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pollFD, 1, Int32((left / .milliseconds(1)).rounded(.up)))
                if ready < 0, errno == EINTR { continue }
                guard ready > 0 else { break }
                let count = read(statusFD, buffer.baseAddress! + received, buffer.count - received)
                if count > 0 {
                    received += count
                } else if count < 0, errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            return received
        }
        return received == MemoryLayout.size(ofValue: report) ? report : nil
    }

    /// `onOutput` runs on the reader thread, in order, for every chunk read from the master.
    /// `helper` is `percolator-pty-helper` (`PTYSpawnHelper.url` unless a test says otherwise); nil throws `spawnHelperMissing`.
    static func launch(
        _ configuration: PTYConfiguration,
        registry: ProcessGroupRegistry = .shared,
        helper: URL? = PTYSpawnHelper.url,
        onDescriptors: (([Int32]) throws -> Void)? = nil,
        onOutput: @escaping @Sendable (Data) -> Void
    ) throws -> PTYProcess {
        guard let helper else { throw ManagedProcessError.spawnHelperMissing }
        let descriptors = try openPTY(size: configuration.size, onDescriptors: onDescriptors)
        let childPID: pid_t
        do {
            childPID = try spawn(configuration, helper: helper, descriptors: descriptors)
        } catch {
            descriptors.all.forEach { close($0) }
            throw error
        }
        // Only the helper may hold the write end now, so EOF means it exec'd.
        close(descriptors.statusWrite)
        let failure = awaitExec(statusFD: descriptors.statusRead)
        close(descriptors.statusRead)
        if let failure {
            // The helper exits right after reporting; reap it here, it never became a terminal.
            var status: Int32 = 0
            while waitpid(childPID, &status, 0) == -1, errno == EINTR {}
            descriptors.pty.forEach { close($0) }
            throw failure.step == 1 ? ManagedProcessError.controllingTerminalFailed(errno: failure.code) : ManagedProcessError.spawnFailed(errno: failure.code)
        }
        // The slave's device number identifies the terminal even after its session leader is gone (see ProcessGroupLedger).
        var slaveStat = stat()
        let tty: dev_t? = fstat(descriptors.slave, &slaveStat) == 0 ? slaveStat.st_rdev : nil
        close(descriptors.slave)

        let process = PTYProcess(group: ProcessGroup(pid: childPID, registry: registry, tty: tty), master: descriptors.master)
        Thread.detachNewThread { process.readLoop(onOutput) }
        Thread.detachNewThread { process.writeLoop() }
        process.group.startReaper { [process] _ in process.closeInput() }
        return process
    }

    // MARK: Input

    /// Queues `bytes` for the child. False (and nothing queued) if that would exceed `maxPendingInput`, or the process is gone.
    func send(_ bytes: Data) -> Bool {
        let accepted = input.withLock { input -> Bool in
            guard !input.closed, input.pending.count + bytes.count <= Self.maxPendingInput else { return false }
            input.pending.append(bytes)
            return true
        }
        if accepted, !bytes.isEmpty { writerWake.signal() }
        return accepted
    }

    /// Test seam: bytes queued for the child and not yet written.
    var pendingInputCount: Int { input.withLock { $0.pending.count } }

    /// Test seam: stops (or restarts) the writer draining the queue, so the bound can be checked without racing it.
    func setWriterPaused(_ paused: Bool) {
        input.withLock { $0.writerPaused = paused }
        if !paused { writerWake.signal() }
    }

    /// Refuses further input, drops what's queued and wakes the writer so it can exit.
    private func closeInput() {
        input.withLock { input in
            input.closed = true
            input.pending = Data()
        }
        writerWake.signal()
    }

    private func writeLoop() {
        defer { writerFinished.withLock { $0 = true } }
        while true {
            writerWake.wait()
            drain: while true {
                let chunk = input.withLock { input -> Data? in input.closed ? nil : (input.writerPaused ? Data() : Data(input.pending.prefix(Self.readChunk))) }
                guard let chunk else { return }
                if chunk.isEmpty { break drain }
                enum Outcome { case wrote(Int), full, closed }
                // Non-blocking write under the descriptor lock, so the master can't be closed or reused mid-call.
                let outcome = master.withLock { fd -> Outcome in
                    guard fd >= 0 else { return .closed }
                    let written = chunk.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
                    if written >= 0 { return .wrote(written) }
                    if errno == EAGAIN || errno == EINTR { return .full }
                    return .closed
                }
                switch outcome {
                case let .wrote(count):
                    input.withLock { input in
                        if !input.closed { input.pending.removeSubrange(0 ..< min(count, input.pending.count)) }
                    }
                case .closed:
                    closeInput()
                    return
                case .full:
                    // Wait without the lock for room; a stale descriptor only costs one round, and the closed check on the
                    // next iteration ends the loop.
                    let fd = master.withLock { $0 }
                    if fd >= 0 {
                        var pollFD = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        _ = poll(&pollFD, 1, 50)
                    }
                }
            }
        }
    }

    // MARK: Output

    private func readLoop(_ onOutput: @Sendable (Data) -> Void) {
        // Only this thread closes the master, so reading it outside the lock is safe.
        let fd = master.withLock { $0 }
        var buffer = [UInt8](repeating: 0, count: Self.readChunk)
        /// `more` is false at end of stream (EOF/EIO); `wouldBlock` when nothing is readable right now; `bytes` is what was delivered.
        func readOnce() -> (more: Bool, wouldBlock: Bool, bytes: Int) {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                onOutput(Data(buffer[0 ..< count]))
                return (true, false, count)
            }
            if count < 0, errno == EINTR { return (true, false, 0) }
            if count < 0, errno == EAGAIN { return (true, true, 0) }
            return (false, false, 0)
        }
        // Once the leader is reaped and its group is empty, only an escaped process can still hold the terminal open (and
        // keep it busy). What it prints from then on is bounded in bytes and time, so a flood can't pin this thread.
        var afterExit: (deadline: ContinuousClock.Instant, bytes: Int)?
        loop: while true {
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pollFD, 1, 100)
            if ready > 0 {
                let result = readOnce()
                if !result.more { break loop }
                afterExit?.bytes += result.bytes
            } else if ready == 0 || errno == EINTR {
                // Idle: drain what's buffered and stop.
                if group.termination != nil, !group.signal(0) {
                    var drained = afterExit?.bytes ?? 0
                    let deadline = afterExit?.deadline ?? ContinuousClock.now + Self.finalDrainTime
                    while drained < Self.finalDrainBytes, ContinuousClock.now < deadline {
                        let result = readOnce()
                        guard result.more, !result.wouldBlock else { break }
                        drained += result.bytes
                    }
                    break loop
                }
            } else {
                break loop
            }
            if afterExit == nil, group.termination != nil, !group.signal(0) {
                afterExit = (ContinuousClock.now + Self.finalDrainTime, 0)
            }
            if let afterExit, afterExit.bytes >= Self.finalDrainBytes || ContinuousClock.now >= afterExit.deadline { break loop }
        }
        master.withLock { fd in
            if fd >= 0 { close(fd) }
            fd = -1
        }
        closeInput()
        outputDrained.withLock { $0 = true }
    }

    // MARK: Control

    /// Sets the window size. The terminal is the child's controlling terminal, so the kernel sends SIGWINCH to its
    /// foreground job (the shell, a job it runs, or a hand-off's `claude`), and only when the size changed.
    func resize(_ size: PTYSize) throws {
        var window = winsize(ws_row: size.rows, ws_col: size.cols, ws_xpixel: 0, ws_ypixel: 0)
        try master.withLock { fd in
            guard fd >= 0 else { throw ManagedProcessError.inputClosed }
            if ioctl(fd, TIOCSWINSZ, &window) != 0 { throw ManagedProcessError.writeFailed(errno: errno) }
        }
    }

    /// Resolves when the child has exited and its output has drained (or 2 s after exit if a stray holder keeps the slave open).
    func waitForExit() async -> Termination {
        let termination = await group.waitForExit()
        closeInput()
        let deadline = ContinuousClock.now + Self.drainGrace
        while !outputDrained.withLock({ $0 }), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { break }
        }
        return termination
    }

    /// SIGHUP and SIGTERM to the whole group, then SIGKILL after `grace` if it hasn't emptied.
    @discardableResult
    func terminate(grace: Duration = .seconds(3)) async -> Termination {
        await group.terminate(signals: [SIGHUP, SIGTERM], grace: grace)
        return await waitForExit()
    }
}
