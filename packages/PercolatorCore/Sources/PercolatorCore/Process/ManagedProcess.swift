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

    let group: ProcessGroup
    var pid: pid_t { group.pid }
    /// stdout, one element per line. Finishes when the child (and anything it spawned) closes stdout.
    let output: AsyncStream<ProcessOutput>
    private let input: Mutex<Int32>
    private let stderrTail = Mutex(Data())
    private let stderrDrained = Mutex(false)
    /// Serialises writers; held for a whole write but never by `closeInput`, so closing can't wait on a stuck writer.
    private let writeGate = Mutex(())

    private init(group: ProcessGroup, input: Int32, output: AsyncStream<ProcessOutput>) {
        self.group = group
        self.input = Mutex(input)
        self.output = output
    }

    deinit {
        closeInput()
    }

    /// The six descriptors of the three stdio pipes. The child gets `inRead`, `outWrite` and `errWrite`.
    private struct Pipes {
        var inRead: Int32 = -1, inWrite: Int32 = -1
        var outRead: Int32 = -1, outWrite: Int32 = -1
        var errRead: Int32 = -1, errWrite: Int32 = -1

        var childEnds: [Int32] { [inRead, outWrite, errWrite] }
        var parentEnds: [Int32] { [inWrite, outRead, errRead] }
        var all: [Int32] { childEnds + parentEnds }
    }

    private static func check(_ rc: Int32) throws {
        if rc != 0 { throw ManagedProcessError.spawnFailed(errno: rc) }
    }

    /// For calls that return -1 and set errno (pipe, fcntl).
    @discardableResult
    private static func checkSystem(_ rc: Int32) throws -> Int32 {
        if rc == -1 { throw ManagedProcessError.spawnFailed(errno: errno) }
        return rc
    }

    /// Creates the pipes and marks every end CLOEXEC under `SpawnGate`; closes whatever it opened if anything fails.
    /// `onPipes` (a test seam) is told, after each pipe is created, every descriptor opened so far; it may throw to simulate a failure.
    private static func makePipes(onPipes: (([Int32]) throws -> Void)?) throws -> Pipes {
        try SpawnGate.withLock {
            var pipes = Pipes()
            var opened: [Int32] = []
            do {
                var fds: [Int32] = [-1, -1]
                try checkSystem(pipe(&fds))
                opened += fds
                (pipes.inRead, pipes.inWrite) = (fds[0], fds[1])
                try onPipes?(opened)
                try checkSystem(pipe(&fds))
                opened += fds
                (pipes.outRead, pipes.outWrite) = (fds[0], fds[1])
                try onPipes?(opened)
                try checkSystem(pipe(&fds))
                opened += fds
                (pipes.errRead, pipes.errWrite) = (fds[0], fds[1])
                try onPipes?(opened)
                // No end may leak into children spawned concurrently (git, other agents): a leaked read end of stdin
                // would keep the pipe open after our child exits. The dup2 file actions make the child's own copies inheritable.
                for fd in opened {
                    try checkSystem(fcntl(fd, F_SETFD, FD_CLOEXEC))
                }
                // Writing after the child exits must fail with EPIPE, not raise SIGPIPE.
                try checkSystem(fcntl(pipes.inWrite, F_SETNOSIGPIPE, 1))
                // Non-blocking so a child that stops reading stdin can't wedge a writer inside write(2).
                let flags = try checkSystem(fcntl(pipes.inWrite, F_GETFL))
                try checkSystem(fcntl(pipes.inWrite, F_SETFL, flags | O_NONBLOCK))
            } catch {
                opened.forEach { close($0) }
                throw error
            }
            return pipes
        }
    }

    private static func spawn(_ configuration: ProcessConfiguration, pipes: Pipes) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_adddup2(&actions, pipes.inRead, STDIN_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, pipes.outWrite, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, pipes.errWrite, STDERR_FILENO))
        try check(posix_spawn_file_actions_addchdir(&actions, configuration.currentDirectory.path))

        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT)))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in resetSignals { sigaddset(&defaults, signal) }
        try check(posix_spawnattr_setsigdefault(&attributes, &defaults))
        var mask = sigset_t()
        sigemptyset(&mask)
        try check(posix_spawnattr_setsigmask(&attributes, &mask))

        let argv = ([configuration.executable.path] + configuration.arguments).map { strdup($0) } + [nil]
        let envp = configuration.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, configuration.executable.path, &actions, &attributes, argv, envp))
        return pid
    }

    static func launch(_ configuration: ProcessConfiguration, maxLineLength: Int = defaultMaxLineLength, registry: ProcessGroupRegistry = .shared, onPipes: (([Int32]) throws -> Void)? = nil) throws -> ManagedProcess {
        let pipes = try makePipes(onPipes: onPipes)
        let childPID: pid_t
        do {
            childPID = try spawn(configuration, pipes: pipes)
        } catch {
            pipes.all.forEach { close($0) }
            throw error
        }
        pipes.childEnds.forEach { close($0) }

        let (output, continuation) = AsyncStream.makeStream(of: ProcessOutput.self)
        let process = ManagedProcess(group: ProcessGroup(pid: childPID, registry: registry), input: pipes.inWrite, output: output)
        let stdout = pipes.outRead
        let stderr = pipes.errRead
        // Dedicated threads: these block in read(2)/waitpid(2) for the process's whole life.
        Thread.detachNewThread {
            readLines(from: stdout, maxLineLength: maxLineLength, into: continuation)
        }
        Thread.detachNewThread {
            process.readStderr(from: stderr)
        }
        process.group.startReaper()
        return process
    }

    /// Writes all of `data` to the child's stdin. Throws `inputClosed` if stdin is (or gets) closed mid-write.
    func write(_ data: Data) throws {
        guard !data.isEmpty else { return }
        try writeGate.withLock { _ in
            var offset = 0
            while offset < data.count {
                // The descriptor lock is held per attempt only, so `closeInput` can interleave and unblock us.
                let result: Result<Int, ManagedProcessError> = input.withLock { fd in
                    guard fd >= 0 else { return .failure(.inputClosed) }
                    let written = data.withUnsafeBytes { buffer in
                        Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    }
                    if written >= 0 { return .success(written) }
                    let code = errno
                    if code == EAGAIN || code == EINTR { return .success(-1) }
                    return .failure(.writeFailed(errno: code))
                }
                switch result {
                case let .success(written) where written >= 0:
                    offset += written
                case .success:
                    // Pipe full: wait (without the lock) for room, re-checking for close every 50 ms.
                    // Polling a descriptor that was just closed only costs one wait round.
                    let fd = input.withLock { $0 }
                    if fd >= 0 {
                        var pollFD = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        _ = poll(&pollFD, 1, 50)
                    }
                case let .failure(error):
                    throw error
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

    var termination: Termination? { group.termination }

    /// The last `stderrTailLength` bytes the child wrote to stderr.
    var stderrText: String {
        String(decoding: stderrTail.withLock { $0 }, as: UTF8.self)
    }

    /// Waits for the child to exit and, briefly, for its stderr to drain so `stderrText` is complete.
    func waitForExit() async -> Termination {
        let termination = await group.waitForExit()
        // A surviving grandchild can hold stderr open, so don't wait for EOF forever.
        let deadline = ContinuousClock.now + .seconds(2)
        while !stderrDrained.withLock({ $0 }), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { break }
        }
        return termination
    }

    /// SIGTERMs the whole process group, then SIGKILLs whatever is left of it if it hasn't emptied after `grace`
    /// (leader or any member ignoring SIGTERM). Also closes stdin. Safe after the leader has already exited.
    @discardableResult
    func terminate(grace: Duration = .seconds(3)) async -> Termination {
        // Signal first and without any lock a blocked writer might hold.
        group.signal(SIGTERM)
        closeInput()
        await group.terminate(signals: [], grace: grace)
        return await waitForExit()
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
        stderrDrained.withLock { $0 = true }
    }
}
