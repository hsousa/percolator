import Darwin
import Foundation
import Synchronization

struct ProcessConfiguration: Equatable, Sendable {
    var executable: URL
    var arguments: [String]
    /// The child's entire environment; nothing is inherited from the daemon.
    var environment: [String: String]
    var currentDirectory: URL
    /// Extra descriptors the child inherits: child fd -> parent fd. Targets must be >= 3 (stdio is `ManagedProcess`'s);
    /// sources must be open. The parent keeps ownership of its sources (the caller closes them). Everything not listed
    /// is closed in the child (`POSIX_SPAWN_CLOEXEC_DEFAULT`).
    var inheritedFDs: [Int32: Int32] = [:]
    /// Its own session, so it has no controlling terminal: nothing it starts can ask through `/dev/tty`. Signals reach its
    /// group either way.
    var newSession = false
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
    /// `write(_:deadline:)` found the pipe still full at the deadline (the child isn't reading stdin).
    case writeTimedOut
    /// `PTYProcess` couldn't find `percolator-pty-helper` (see `PTYSpawnHelper`).
    case spawnHelperMissing
    /// The pty helper couldn't make the terminal its controlling terminal (`TIOCSCTTY`).
    case controllingTerminalFailed(errno: Int32)
    /// The pty helper exited, or stopped answering, without exec'ing the program or reporting why (a partial report or
    /// its usage exit).
    case spawnHelperFailed
    /// The pty helper neither exec'd the program nor reported why within `PTYProcess.execTimeout`.
    case spawnHelperTimedOut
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

/// The queue between a child's stdout reader thread and the consumer of `ManagedProcess.output`. The reader blocks in
/// `push` once `highWater` bytes are waiting, so it stops reading the pipe and the child itself blocks on write: a consumer
/// that falls behind costs the child some speed instead of the daemon unbounded memory. One line may overshoot the mark.
/// `cancel` (the consumer went away) drops what is queued and lets the reader drain the pipe without blocking.
final class OutputBuffer: @unchecked Sendable {
    private let condition = NSCondition()
    private var items: [ProcessOutput] = []
    private var head = 0
    private var bytes = 0
    private var finished = false
    private var cancelled = false
    private var waiter: CheckedContinuation<ProcessOutput?, Never>?
    let highWater: Int

    init(highWater: Int) {
        precondition(highWater > 0, "highWater must be positive")
        self.highWater = highWater
    }

    private static func size(_ output: ProcessOutput) -> Int {
        if case let .line(data) = output { data.count } else { 0 }
    }

    /// Bytes queued and not yet consumed.
    var bufferedBytes: Int {
        condition.lock()
        defer { condition.unlock() }
        return bytes
    }

    /// Reader thread only: queues `output`, first waiting for room.
    func push(_ output: ProcessOutput) {
        condition.lock()
        while bytes >= highWater, !cancelled { condition.wait() }
        guard !cancelled else {
            condition.unlock()
            return
        }
        if let waiter {
            self.waiter = nil
            condition.unlock()
            waiter.resume(returning: output)
            return
        }
        items.append(output)
        bytes += Self.size(output)
        condition.unlock()
    }

    /// Reader thread only: no more output will come.
    func finish() {
        condition.lock()
        finished = true
        let waiter = self.waiter
        self.waiter = nil
        condition.unlock()
        waiter?.resume(returning: nil)
    }

    func cancel() {
        condition.lock()
        cancelled = true
        items.removeAll()
        head = 0
        bytes = 0
        let waiter = self.waiter
        self.waiter = nil
        condition.broadcast()
        condition.unlock()
        waiter?.resume(returning: nil)
    }

    func next() async -> ProcessOutput? {
        await withCheckedContinuation { take($0) }
    }

    private func take(_ continuation: CheckedContinuation<ProcessOutput?, Never>) {
        condition.lock()
        if head < items.count {
            let item = items[head]
            head += 1
            bytes -= Self.size(item)
            if head == items.count {
                items.removeAll(keepingCapacity: true)
                head = 0
            } else if head >= 64, head * 2 >= items.count {
                items.removeFirst(head)
                head = 0
            }
            condition.broadcast()
            condition.unlock()
            continuation.resume(returning: item)
        } else if finished || cancelled {
            condition.unlock()
            continuation.resume(returning: nil)
        } else {
            waiter = continuation
            condition.unlock()
        }
    }

    /// The consumer's view: ends with the child's stdout; cancelling the consuming task cancels the buffer.
    var stream: AsyncStream<ProcessOutput> {
        AsyncStream(unfolding: { await self.next() }, onCancel: { self.cancel() })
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
    /// Output bytes that may wait unread before the child is made to wait (see `OutputBuffer`).
    static let defaultOutputHighWater = 32 * 1024 * 1024
    static let stderrTailLength = 8 * 1024
    static let stdoutTailLength = 8 * 1024

    let group: ProcessGroup
    var pid: pid_t { group.pid }
    /// stdout, one element per line. Finishes when the child (and anything it spawned) closes stdout. Bounded: a consumer
    /// that stops reading makes the child block on write once `defaultOutputHighWater` bytes are waiting.
    let output: AsyncStream<ProcessOutput>
    private let outputBuffer: OutputBuffer
    /// Bytes of stdout waiting for the consumer.
    var bufferedOutputBytes: Int { outputBuffer.bufferedBytes }
    private let input: Mutex<Int32>
    /// Whether the stdout tail is kept (`launch(keepsStdoutTail:)`): a sign-in reads its link and prompt from it.
    private let keepsStdoutTail: Bool
    /// What the reader threads fill. They hold only this, never the process: a reader holding it would keep `deinit`
    /// (which closes stdin) from running while the child lives, and a child reading stdin until EOF would never exit (#496).
    private let tails = Tails()
    /// Serialises writers; held for a whole write but never by `closeInput`, so closing can't wait on a stuck writer.
    private let writeGate = Mutex(())

    /// The bounded stderr tail and the stdout tail (unterminated last line included: `output` only yields whole lines),
    /// with whether each reader has drained its pipe.
    private final class Tails: Sendable {
        let stderr = Mutex(Data())
        let stderrDrained = Mutex(false)
        let stdout = Mutex(Data())
        let stdoutDrained = Mutex(false)

        static func append(_ bytes: some Collection<UInt8>, to tail: borrowing Mutex<Data>, limit: Int) {
            tail.withLock { tail in
                tail.append(contentsOf: bytes)
                if tail.count > limit { tail.removeFirst(tail.count - limit) }
            }
        }
    }

    private init(group: ProcessGroup, input: Int32, outputBuffer: OutputBuffer, keepsStdoutTail: Bool) {
        self.group = group
        self.keepsStdoutTail = keepsStdoutTail
        self.input = Mutex(input)
        self.outputBuffer = outputBuffer
        self.output = outputBuffer.stream
    }

    deinit {
        closeInput()
        // Nobody can read the output any more; don't leave the reader thread waiting for room.
        outputBuffer.cancel()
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

    /// Creates the pipes and marks every end CLOEXEC under `SpawnGate`; closes whatever it opened if anything fails.
    /// `onPipes` (a test seam) is told, after each pipe is created, every descriptor opened so far; it may throw to simulate a failure.
    private static func makePipes(onPipes: (([Int32]) throws -> Void)?) throws -> Pipes {
        try SpawnGate.withLock {
            var pipes = Pipes()
            var opened: [Int32] = []
            do {
                var fds: [Int32] = [-1, -1]
                try Spawn.checkSystem(pipe(&fds))
                opened += fds
                (pipes.inRead, pipes.inWrite) = (fds[0], fds[1])
                try onPipes?(opened)
                try Spawn.checkSystem(pipe(&fds))
                opened += fds
                (pipes.outRead, pipes.outWrite) = (fds[0], fds[1])
                try onPipes?(opened)
                try Spawn.checkSystem(pipe(&fds))
                opened += fds
                (pipes.errRead, pipes.errWrite) = (fds[0], fds[1])
                try onPipes?(opened)
                // No end may leak into children spawned concurrently (git, other agents): a leaked read end of stdin
                // would keep the pipe open after our child exits. The dup2 file actions make the child's own copies inheritable.
                for fd in opened {
                    try Spawn.checkSystem(fcntl(fd, F_SETFD, FD_CLOEXEC))
                }
                // Writing after the child exits must fail with EPIPE, not raise SIGPIPE.
                try Spawn.checkSystem(fcntl(pipes.inWrite, F_SETNOSIGPIPE, 1))
                // Non-blocking so a child that stops reading stdin can't wedge a writer inside write(2).
                let flags = try Spawn.checkSystem(fcntl(pipes.inWrite, F_GETFL))
                try Spawn.checkSystem(fcntl(pipes.inWrite, F_SETFL, flags | O_NONBLOCK))
            } catch {
                opened.forEach { close($0) }
                throw error
            }
            return pipes
        }
    }

    /// Rejects mappings the file actions can't carry out faithfully: stdio targets, closed sources, or a source that
    /// another mapping's earlier dup2 would overwrite.
    private static func validate(inheritedFDs: [Int32: Int32]) throws {
        let targets = Set(inheritedFDs.keys)
        for (target, source) in inheritedFDs {
            guard target > STDERR_FILENO else { throw ManagedProcessError.spawnFailed(errno: EINVAL) }
            guard source >= 0, fcntl(source, F_GETFD) != -1 else { throw ManagedProcessError.spawnFailed(errno: EBADF) }
            if source != target, targets.contains(source) { throw ManagedProcessError.spawnFailed(errno: EINVAL) }
        }
    }

    /// A stdio pipe end sitting on an inherited target or on fd 0-2 (possible when the daemon's own stdio is closed)
    /// would be overwritten by an earlier dup2 (or keep CLOEXEC on a dup2 onto itself); such ends are duplicated
    /// (CLOEXEC) above every target. Returns the ends to dup2 onto stdio and the copies the caller closes after the
    /// spawn (closed here on failure).
    static func relocate(stdioEnds: [Int32], awayFrom inherited: [Int32: Int32]) throws -> (ends: [Int32], copies: [Int32]) {
        var ends = stdioEnds
        var copies: [Int32] = []
        let floor = max(inherited.keys.max() ?? 0, STDERR_FILENO) + 1
        do {
            for index in ends.indices where ends[index] <= STDERR_FILENO || inherited[ends[index]] != nil {
                let copy = try Spawn.checkSystem(fcntl(ends[index], F_DUPFD_CLOEXEC, floor))
                copies.append(copy)
                ends[index] = copy
            }
        } catch {
            copies.forEach { close($0) }
            throw error
        }
        return (ends, copies)
    }

    private static func spawn(_ configuration: ProcessConfiguration, pipes: Pipes) throws -> pid_t {
        let inherited = configuration.inheritedFDs
        try validate(inheritedFDs: inherited)
        let (stdioEnds, moved) = try relocate(stdioEnds: pipes.childEnds, awayFrom: inherited)
        defer { moved.forEach { close($0) } }
        return try Spawn.spawn(
            path: configuration.executable.path,
            arguments: [configuration.executable.path] + configuration.arguments,
            environment: configuration.environment,
            flags: (configuration.newSession ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETPGROUP) | POSIX_SPAWN_CLOEXEC_DEFAULT,
            configureActions: { actions in
                for (target, source) in inherited.sorted(by: { $0.key < $1.key }) {
                    // dup2 onto itself is a no-op that would leave CLOEXEC set; addinherit_np clears it.
                    if source == target {
                        try Spawn.check(posix_spawn_file_actions_addinherit_np(&actions, target))
                    } else {
                        try Spawn.check(posix_spawn_file_actions_adddup2(&actions, source, target))
                    }
                }
                try Spawn.check(posix_spawn_file_actions_adddup2(&actions, stdioEnds[0], STDIN_FILENO))
                try Spawn.check(posix_spawn_file_actions_adddup2(&actions, stdioEnds[1], STDOUT_FILENO))
                try Spawn.check(posix_spawn_file_actions_adddup2(&actions, stdioEnds[2], STDERR_FILENO))
                try Spawn.check(posix_spawn_file_actions_addchdir(&actions, configuration.currentDirectory.path))
            },
            configureAttributes: { attributes in
                try Spawn.check(posix_spawnattr_setpgroup(&attributes, 0))
            })
    }

    static func launch(
        _ configuration: ProcessConfiguration, maxLineLength: Int = defaultMaxLineLength,
        outputHighWater: Int = defaultOutputHighWater, registry: ProcessGroupRegistry = .shared,
        keepsStdoutTail: Bool = false, onPipes: (([Int32]) throws -> Void)? = nil
    ) throws -> ManagedProcess {
        let pipes = try makePipes(onPipes: onPipes)
        let childPID: pid_t
        do {
            childPID = try spawn(configuration, pipes: pipes)
        } catch {
            pipes.all.forEach { close($0) }
            throw error
        }
        pipes.childEnds.forEach { close($0) }

        let buffer = OutputBuffer(highWater: outputHighWater)
        let process = ManagedProcess(group: ProcessGroup(pid: childPID, registry: registry), input: pipes.inWrite, outputBuffer: buffer, keepsStdoutTail: keepsStdoutTail)
        let stdout = pipes.outRead
        let stderr = pipes.errRead
        let tails = process.tails
        // Dedicated threads: these block in read(2)/waitpid(2) for the process's whole life. They capture `tails`, not
        // `process` (see `tails`).
        Thread.detachNewThread {
            let onChunk: ((Data) -> Void)? = keepsStdoutTail ? { (bytes: Data) in Tails.append(bytes, to: tails.stdout, limit: stdoutTailLength) } : nil
            readLines(from: stdout, maxLineLength: maxLineLength, into: buffer, onChunk: onChunk)
            tails.stdoutDrained.withLock { $0 = true }
        }
        Thread.detachNewThread {
            readStderr(from: stderr, into: tails)
        }
        process.group.startReaper()
        return process
    }

    /// Writes all of `data` to the child's stdin. Throws `inputClosed` if stdin is (or gets) closed mid-write.
    func write(_ data: Data) throws {
        try write(data, deadline: nil)
    }

    /// Like `write(_:)`, but throws `writeTimedOut` if the pipe is still full once `deadline` passes (bytes already
    /// written stay written).
    func write(_ data: Data, deadline: ContinuousClock.Instant) throws {
        try write(data, deadline: Optional(deadline))
    }

    private func write(_ data: Data, deadline: ContinuousClock.Instant?) throws {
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
                    if let deadline, ContinuousClock.now >= deadline { throw ManagedProcessError.writeTimedOut }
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
        String(decoding: tails.stderr.withLock { $0 }, as: UTF8.self)
    }

    /// The last `stdoutTailLength` bytes of stdout, unterminated last line included; "" unless launched with `keepsStdoutTail`.
    var stdoutText: String {
        String(decoding: tails.stdout.withLock { $0 }, as: UTF8.self)
    }

    /// Waits for the child to exit and, briefly, for its stderr (and a kept stdout tail) to drain so `stderrText`
    /// (and `stdoutText`) is complete.
    func waitForExit() async -> Termination {
        let termination = await group.waitForExit()
        // A surviving grandchild can hold stderr open, so don't wait for EOF forever.
        let deadline = ContinuousClock.now + .seconds(2)
        while !(tails.stderrDrained.withLock({ $0 }) && (!keepsStdoutTail || tails.stdoutDrained.withLock({ $0 }))), ContinuousClock.now < deadline {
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

    private static func readLines(from fd: Int32, maxLineLength: Int, into buffer: OutputBuffer, onChunk: ((Data) -> Void)? = nil) {
        var splitter = LineSplitter(maxLineLength: maxLineLength)
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            let bytes = Data(chunk[0 ..< count])
            onChunk?(bytes)
            for output in splitter.append(bytes) {
                buffer.push(output)
            }
        }
        if let last = splitter.finish() { buffer.push(last) }
        close(fd)
        buffer.finish()
    }

    private static func readStderr(from fd: Int32, into tails: Tails) {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            Tails.append(buffer[0 ..< count], to: tails.stderr, limit: stderrTailLength)
        }
        close(fd)
        tails.stderrDrained.withLock { $0 = true }
    }
}
