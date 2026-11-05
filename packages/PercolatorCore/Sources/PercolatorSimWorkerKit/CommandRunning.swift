import Foundation

public struct CommandResult: Sendable, Equatable {
    public var status: Int32
    public var stdout: String
    public var stderr: String

    public init(status: Int32, stdout: String = "", stderr: String = "") {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CommandError: Error, Equatable, CustomStringConvertible {
    case timedOut(String)
    case cancelled
    case launchFailed(String)

    public var description: String {
        switch self {
        case .timedOut(let command): return "\(command) timed out"
        case .cancelled: return "cancelled"
        case .launchFailed(let reason): return "launch failed: \(reason)"
        }
    }
}

/// Runs one child process to completion (no shell). Fakeable in tests.
public protocol CommandRunning: Sendable {
    func run(_ executable: String, _ args: [String], timeout: Duration) async throws -> CommandResult
}

/// Real runner: no shell, explicit minimal environment (`DEVELOPER_DIR` only, from the resolved developer dir), the
/// child spawned (`posix_spawn`) as leader of its own process group with only fds 0 (null), 1, 2 (pipes) inherited.
/// A deadline per call (SIGTERM to the whole group, then SIGKILL to the group after `killGrace`), the same on task
/// cancellation; output capped at 1 MiB per stream (excess is read and discarded, so a chatty child never blocks).
/// Pipes are read concurrently; after the child exits they are read for at most `postExitDrain` more (a daemonized
/// grandchild holding a pipe cannot hang the call).
///
/// Every live child is tracked in `children` (default `ChildRegistry.shared`) so the worker can kill them when it exits:
/// each child leads its own process group, so the daemon's signal to the worker never reaches it (an orphaned clang).
public struct ProcessCommandRunner: CommandRunning {
    private let developerDir: DeveloperDirBox
    private let killGrace: Duration
    private let children: ChildRegistry

    public init(developerDir: @escaping @Sendable () -> String = DeveloperDirectory.resolve, killGrace: Duration = .seconds(2),
                children: ChildRegistry = .shared) {
        self.developerDir = DeveloperDirBox(developerDir)
        self.killGrace = killGrace
        self.children = children
    }

    public func run(_ executable: String, _ args: [String], timeout: Duration) async throws -> CommandResult {
        let control = ChildControl(grace: killGrace, registry: children)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CommandResult, any Error>) in
                // Off the cooperative pool: the lazy `xcode-select -p` and the child wait both block.
                DispatchQueue.global().async {
                    do {
                        continuation.resume(returning: try Self.execute(
                            executable, args, environment: environment(), timeout: timeout, control: control))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            control.cancel()
        }
    }

    /// Blocking variant for synchronous callers (never from the cooperative pool).
    public func runBlocking(_ executable: String, _ args: [String], timeout: Duration) throws -> CommandResult {
        try Self.execute(executable, args, environment: environment(), timeout: timeout,
                         control: ChildControl(grace: killGrace, registry: children))
    }

    func environment() -> [String: String] {
        let dir = developerDir.value
        return dir.isEmpty ? [:] : ["DEVELOPER_DIR": dir]
    }

    static let outputCap = 1 << 20
    static let postExitDrain: Double = 1.0

    static func execute(
        _ executable: String, _ args: [String], environment: [String: String], timeout: Duration, control: ChildControl
    ) throws -> CommandResult {
        var outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        guard pipe(&outPipe) == 0 else { throw CommandError.launchFailed("pipe: \(String(cString: strerror(errno)))") }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            throw CommandError.launchFailed("pipe: \(String(cString: strerror(errno)))")
        }
        for fd in outPipe + errPipe { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        let (pid, spawnError) = spawn(executable, args, environment: environment, stdout: outPipe[1], stderr: errPipe[1])
        close(outPipe[1]); close(errPipe[1])
        guard spawnError == 0 else {
            close(outPipe[0]); close(errPipe[0])
            throw CommandError.launchFailed(String(cString: strerror(spawnError)))
        }
        control.attach(pid: pid)
        let readers = [PipeReader(fd: outPipe[0]), PipeReader(fd: errPipe[0])]
        let group = DispatchGroup()
        for reader in readers {
            group.enter()
            DispatchQueue.global().async { reader.run(); group.leave() }
        }
        let deadline = DispatchWorkItem { control.expire() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout.seconds, execute: deadline)
        // Wait for the exit WITHOUT reaping first: while the leader is a zombie its pid (= the group id) can't be reused,
        // so `markExited` can still signal the group safely; reaping comes after.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
        let stop = control.markExited()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        deadline.cancel()
        readers.forEach { $0.childExited() }
        group.wait()
        close(outPipe[0]); close(errPipe[0])
        if stop.cancelled { throw CommandError.cancelled }
        if stop.stopped { throw CommandError.timedOut(executable) }
        // Exit code, or the signal number when the child was killed by one.
        let signal = status & 0x7f
        let code = signal == 0 ? (status >> 8) & 0xff : signal
        return CommandResult(status: code, stdout: readers[0].buffer.string, stderr: readers[1].buffer.string)
    }

    /// `posix_spawn` as leader of a new process group, fds 0/1/2 only. Returns (pid, errno-style error).
    private static func spawn(
        _ executable: String, _ args: [String], environment: [String: String], stdout: Int32, stderr: Int32
    ) -> (pid_t, Int32) {
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&actions) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout, 1)
        posix_spawn_file_actions_adddup2(&actions, stderr, 2)
        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + args).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, &argv, &envp)
        return (pid, result)
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

private final class DeveloperDirBox: @unchecked Sendable {
    private let lock = NSLock()
    private let compute: @Sendable () -> String
    private var cached: String?
    init(_ compute: @escaping @Sendable () -> String) { self.compute = compute }
    var value: String {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let value = compute()
        cached = value
        return value
    }
}

private final class CappedBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let cap: Int
    private var data = Data()
    init(cap: Int) { self.cap = cap }
    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        if data.count < cap { data.append(chunk.prefix(cap - data.count)) }
    }
    var string: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Reads one pipe to EOF with `poll` (never blocks past 50 ms without checking the exit bound). Keeps the first
/// `outputCap` bytes, discards the rest.
private final class PipeReader: @unchecked Sendable {
    let buffer = CappedBuffer(cap: ProcessCommandRunner.outputCap)
    private let fd: Int32
    private let lock = NSLock()
    private var exitedAt: UInt64?

    init(fd: Int32) { self.fd = fd }

    func childExited() { lock.lock(); exitedAt = DispatchTime.now().uptimeNanoseconds; lock.unlock() }

    private var drainExpired: Bool {
        lock.lock(); defer { lock.unlock() }
        guard let exitedAt else { return false }
        return Double(DispatchTime.now().uptimeNanoseconds - exitedAt) / 1e9 > ProcessCommandRunner.postExitDrain
    }

    func run() {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while !drainExpired {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 50)
            if ready < 0 { if errno == EINTR { continue } else { return } }
            if ready == 0 { continue }
            let count = read(fd, &chunk, chunk.count)
            if count > 0 { buffer.append(Data(chunk[0..<count])) } else if count == 0 { return } else if errno != EINTR && errno != EAGAIN { return }
        }
    }
}

/// Live children of a `ProcessCommandRunner` (by process group), so the worker can kill them on exit.
public final class ChildRegistry: @unchecked Sendable {
    public static let shared = ChildRegistry()
    private let lock = NSLock()
    private var live: [ObjectIdentifier: ChildControl] = [:]

    public init() {}

    func add(_ control: ChildControl) { lock.withLock { live[ObjectIdentifier(control)] = control } }
    func remove(_ control: ChildControl) { lock.withLock { live[ObjectIdentifier(control)] = nil } }

    /// Number of children not yet exited (tests).
    public var count: Int { lock.withLock { live.count } }

    /// SIGKILLs every live child's process group (worker exit: no grace, nobody waits for the result).
    public func killAll() {
        for control in lock.withLock({ Array(live.values) }) { control.kill() }
    }
}

/// Stops a child's whole process group: SIGTERM, then SIGKILL after `grace`. Stop requests after the child has exited
/// are ignored (a late deadline never turns a finished call into a failure). Every group signal is sent under `lock`
/// while `exited` is false, i.e. while the leader is alive or an unreaped zombie, so its pid (= the group id) cannot have
/// been reused: the delayed SIGKILL never hits an unrelated group. `markExited` (called before reaping) SIGKILLs a
/// stopped group's stragglers (e.g. a grandchild that ignored SIGTERM) at once instead.
final class ChildControl: @unchecked Sendable {
    private let lock = NSLock()
    private let grace: Duration
    private let registry: ChildRegistry?
    private let send: @Sendable (pid_t, Int32) -> Void
    private var pid: pid_t = 0
    private var stopped = false
    private var cancelled = false
    private var exited = false

    init(grace: Duration, registry: ChildRegistry? = nil,
         send: @escaping @Sendable (pid_t, Int32) -> Void = { group, signal in _ = Darwin.kill(-group, signal) }) {
        self.grace = grace
        self.registry = registry
        self.send = send
    }

    /// Spawned with `POSIX_SPAWN_SETPGROUP` pgroup 0, so the process group id is the pid.
    func attach(pid: pid_t) {
        registry?.add(self)
        lock.withLock {
            self.pid = pid
            if stopped { signalLocked(SIGTERM) }
        }
        if lock.withLock({ stopped }) { scheduleKill() }
    }

    func cancel() { stop(cancelled: true) }
    func expire() { stop(cancelled: false) }

    /// The child exited and is NOT yet reaped. Returns whether a stop was requested before that.
    func markExited() -> (stopped: Bool, cancelled: Bool) {
        registry?.remove(self)
        return lock.withLock {
            if stopped && !exited { signalLocked(SIGKILL) }
            exited = true
            return (stopped, cancelled)
        }
    }

    /// Immediate SIGKILL of the group (worker exit), unless already exited.
    func kill() {
        lock.withLock { if !exited { signalLocked(SIGKILL) } }
    }

    private func stop(cancelled isCancel: Bool) {
        let signalled: Bool = lock.withLock {
            if exited { return false }
            stopped = true
            if isCancel { cancelled = true }
            signalLocked(SIGTERM)
            return pid != 0
        }
        if signalled { scheduleKill() }
    }

    /// Caller holds `lock`.
    private func signalLocked(_ signal: Int32) {
        if pid != 0 && !exited { send(pid, signal) }
    }

    private func scheduleKill() {
        DispatchQueue.global().asyncAfter(deadline: .now() + grace.seconds) { [self] in
            lock.withLock { signalLocked(SIGKILL) }
        }
    }
}

/// Worker process exit: every live `ProcessCommandRunner` child group is SIGKILLed first (they lead their own groups, so
/// the daemon's signal to the worker never reaches them), and every open frame ring is unlinked (`RingRegistry`).
public enum WorkerExit {
    /// SIGTERM → kill the children, unlink the rings, exit 0. Keep the returned source alive (pass it to
    /// `finish(keeping:)`).
    public static func killChildrenOnTermination(
        _ registry: ChildRegistry = .shared, rings: RingRegistry = .shared
    ) -> any DispatchSourceSignal {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler {
            cleanUp(registry, rings: rings)
            exit(0)
        }
        source.resume()
        return source
    }

    /// Kills the children, unlinks the rings, then exits 0.
    public static func finish(
        keeping source: (any DispatchSourceSignal)? = nil, _ registry: ChildRegistry = .shared, rings: RingRegistry = .shared
    ) -> Never {
        cleanUp(registry, rings: rings)
        withExtendedLifetime(source) {}
        exit(0)
    }

    /// What both exits run before `exit(0)`: SIGKILL the children, unlink every ring.
    static func cleanUp(_ registry: ChildRegistry, rings: RingRegistry) {
        registry.killAll()
        rings.closeAll()
    }
}
