import Darwin
import Foundation
import Synchronization

struct ProcessConfiguration: Equatable, Sendable {
    var executable: URL
    var arguments: [String]
    /// The child's entire environment; nothing is inherited from the daemon.
    var environment: [String: String]
    var currentDirectory: URL
}

enum ProcessOutput: Equatable, Sendable {
    case line(Data)
    /// A line longer than the limit was dropped; carries its length in bytes.
    case oversizedLine(Int)
}

enum Termination: Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)

    init(waitStatus status: Int32) {
        let signal = status & 0x7F
        self = signal == 0 ? .exited((status >> 8) & 0xFF) : .signaled(signal)
    }
}

enum ManagedProcessError: Error, Equatable, Sendable {
    case spawnFailed(errno: Int32)
    case inputClosed
    case writeFailed(errno: Int32)
}

/// Splits a byte stream into newline-terminated lines, dropping (and reporting) any line over `maxLineLength`.
struct LineSplitter {
    let maxLineLength: Int
    private var pending = Data()
    /// Bytes skipped so far of an oversized line still in progress; 0 when not skipping.
    private var discarded = 0

    init(maxLineLength: Int) {
        self.maxLineLength = maxLineLength
    }

    mutating func append(_ bytes: Data) -> [ProcessOutput] {
        var outputs: [ProcessOutput] = []
        var rest = bytes[...]
        while let newline = rest.firstIndex(of: 0x0A) {
            let part = rest[rest.startIndex ..< newline]
            if discarded > 0 {
                outputs.append(.oversizedLine(discarded + part.count))
                discarded = 0
            } else if pending.count + part.count > maxLineLength {
                outputs.append(.oversizedLine(pending.count + part.count))
                pending = Data()
            } else {
                pending.append(contentsOf: part)
                if !pending.isEmpty { outputs.append(.line(pending)) }
                pending = Data()
            }
            rest = rest[rest.index(after: newline)...]
        }
        if discarded > 0 {
            discarded += rest.count
        } else if pending.count + rest.count > maxLineLength {
            discarded = pending.count + rest.count
            pending = Data()
        } else {
            pending.append(contentsOf: rest)
        }
        return outputs
    }

    /// Whatever is left after the stream ends (a final line without a newline).
    mutating func finish() -> ProcessOutput? {
        defer {
            pending = Data()
            discarded = 0
        }
        if discarded > 0 { return .oversizedLine(discarded) }
        return pending.isEmpty ? nil : .line(pending)
    }
}

/// A long-lived child process (an agent) in its own process group, with line-framed stdout, a bounded
/// stderr tail and TERM→KILL shutdown. Short-lived commands such as git use `ProcessRunner` instead.
///
/// Spawned with `posix_spawn` rather than `Process` so it can get its own process group (signals reach
/// the agent's own children too), default signal dispositions (the daemon ignores SIGPIPE, SIGINT and
/// SIGTERM, which children would otherwise inherit), and no descriptors beyond stdio.
final class ManagedProcess: Sendable {
    static let defaultMaxLineLength = 64 * 1024 * 1024
    static let stderrTailLength = 8 * 1024
    /// Signals reset to their default action in the child.
    private static let resetSignals: [Int32] = [SIGHUP, SIGINT, SIGQUIT, SIGPIPE, SIGALRM, SIGTERM, SIGCHLD, SIGUSR1, SIGUSR2]

    private struct ExitState {
        var termination: Termination?
        var waiters: [CheckedContinuation<Termination, Never>] = []
    }

    let pid: pid_t
    /// stdout, one element per line. Finishes when the child (and anything it spawned) closes stdout.
    let output: AsyncStream<ProcessOutput>
    private let input: Mutex<Int32>
    private let stderrTail = Mutex(Data())
    private let exitState = Mutex(ExitState())

    private init(pid: pid_t, input: Int32, output: AsyncStream<ProcessOutput>) {
        self.pid = pid
        self.input = Mutex(input)
        self.output = output
    }

    deinit {
        closeInput()
    }

    static func launch(_ configuration: ProcessConfiguration, maxLineLength: Int = defaultMaxLineLength) throws -> ManagedProcess {
        var inPipe: [Int32] = [-1, -1]
        var outPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]
        guard pipe(&inPipe) == 0 else { throw ManagedProcessError.spawnFailed(errno: errno) }
        guard pipe(&outPipe) == 0 else {
            let code = errno
            [inPipe[0], inPipe[1]].forEach { close($0) }
            throw ManagedProcessError.spawnFailed(errno: code)
        }
        guard pipe(&errPipe) == 0 else {
            let code = errno
            [inPipe[0], inPipe[1], outPipe[0], outPipe[1]].forEach { close($0) }
            throw ManagedProcessError.spawnFailed(errno: code)
        }
        // No end may leak into children spawned concurrently (git, other agents): a leaked read end of stdin
        // would keep the pipe open after our child exits. The dup2 file actions make the child's own copies inheritable.
        for fd in inPipe + outPipe + errPipe {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }
        // Writing after the child exits must fail with EPIPE, not raise SIGPIPE.
        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], STDERR_FILENO)
        posix_spawn_file_actions_addchdir(&actions, configuration.currentDirectory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in resetSignals { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)

        let argv = ([configuration.executable.path] + configuration.arguments).map { strdup($0) } + [nil]
        let envp = configuration.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, configuration.executable.path, &actions, &attributes, argv, envp)
        for fd in [inPipe[0], outPipe[1], errPipe[1]] { close(fd) }
        guard result == 0 else {
            for fd in [inPipe[1], outPipe[0], errPipe[0]] { close(fd) }
            throw ManagedProcessError.spawnFailed(errno: result)
        }

        let childPID = pid
        let (output, continuation) = AsyncStream.makeStream(of: ProcessOutput.self)
        let process = ManagedProcess(pid: childPID, input: inPipe[1], output: output)
        let stdout = outPipe[0]
        let stderr = errPipe[0]
        // Dedicated threads: these block in read(2)/waitpid(2) for the process's whole life.
        Thread.detachNewThread {
            readLines(from: stdout, maxLineLength: maxLineLength, into: continuation)
        }
        Thread.detachNewThread {
            process.readStderr(from: stderr)
        }
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(childPID, &status, 0) < 0, errno == EINTR {}
            process.finish(Termination(waitStatus: status))
        }
        return process
    }

    /// Writes all of `data` to the child's stdin.
    func write(_ data: Data) throws {
        guard !data.isEmpty else { return }
        try input.withLock { fd in
            guard fd >= 0 else { throw ManagedProcessError.inputClosed }
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < buffer.count {
                    let written = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw ManagedProcessError.writeFailed(errno: errno)
                    }
                    offset += written
                }
            }
        }
    }

    /// Closes the child's stdin (an agent treats EOF as "no more input" and exits once idle).
    func closeInput() {
        input.withLock { fd in
            if fd >= 0 {
                close(fd)
                fd = -1
            }
        }
    }

    var termination: Termination? {
        exitState.withLock { $0.termination }
    }

    /// The last `stderrTailLength` bytes the child wrote to stderr.
    var stderrText: String {
        String(decoding: stderrTail.withLock { $0 }, as: UTF8.self)
    }

    func waitForExit() async -> Termination {
        await withCheckedContinuation { continuation in
            let finished = exitState.withLock { state -> Termination? in
                if let termination = state.termination { return termination }
                state.waiters.append(continuation)
                return nil
            }
            if let finished { continuation.resume(returning: finished) }
        }
    }

    /// Closes stdin and sends SIGTERM to the whole process group, then SIGKILL if it hasn't exited after `grace`.
    @discardableResult
    func terminate(grace: Duration = .seconds(3)) async -> Termination {
        closeInput()
        if let termination { return termination }
        kill(-pid, SIGTERM)
        let deadline = ContinuousClock.now + grace
        while ContinuousClock.now < deadline {
            if let termination { return termination }
            try? await Task.sleep(for: .milliseconds(20))
        }
        if termination == nil { kill(-pid, SIGKILL) }
        return await waitForExit()
    }

    private func finish(_ termination: Termination) {
        let waiters = exitState.withLock { state in
            state.termination = termination
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters {
            waiter.resume(returning: termination)
        }
    }

    private static func readLines(from fd: Int32, maxLineLength: Int, into continuation: AsyncStream<ProcessOutput>.Continuation) {
        var splitter = LineSplitter(maxLineLength: maxLineLength)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            for output in splitter.append(Data(buffer[0 ..< count])) {
                continuation.yield(output)
            }
        }
        if let last = splitter.finish() { continuation.yield(last) }
        close(fd)
        continuation.finish()
    }

    private func readStderr(from fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            stderrTail.withLock { tail in
                tail.append(contentsOf: buffer[0 ..< count])
                if tail.count > Self.stderrTailLength {
                    tail.removeFirst(tail.count - Self.stderrTailLength)
                }
            }
        }
        close(fd)
    }
}
