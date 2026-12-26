import Darwin
import Foundation

/// A command the merge queue runs, its stdout and stderr in one log file (never a pipe: a push outlives the daemon, and a
/// broken pipe would end it).
struct QueueCommand: Sendable {
    var executable: URL
    var arguments: [String]
    var environment: [String: String]
    var directory: URL
    var log: URL
}

/// A running `QueueCommand`, in its own process group.
final class QueueProcess: Sendable {
    let group: ProcessGroup
    let log: URL
    var pid: pid_t { group.pid }

    private init(group: ProcessGroup, log: URL) {
        self.group = group
        self.log = log
    }

    /// `registry`: the daemon's, whose groups die with the daemon (setup, verify); nil for a push, which nothing may kill
    /// (`ProcessGroupLedger` reaps what a crash left, `killAll` what a shutdown did). `suspended`: starts stopped until
    /// `resume`, so its id is on disk before it does anything. Blocking.
    static func launch(_ command: QueueCommand, registry: ProcessGroupRegistry?, suspended: Bool = false) throws -> QueueProcess {
        let manager = FileManager.default
        try manager.createDirectory(
            at: command.log.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
        if suspended { flags |= POSIX_SPAWN_START_SUSPENDED }
        let pid = try Spawn.spawn(
            path: command.executable.path, arguments: [command.executable.path] + command.arguments, environment: command.environment,
            flags: flags,
            configureActions: { actions in
                try Spawn.check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
                try Spawn.check(posix_spawn_file_actions_addopen(
                    &actions, STDOUT_FILENO, command.log.path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o600))
                try Spawn.check(posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO))
                try Spawn.check(posix_spawn_file_actions_addchdir(&actions, command.directory.path))
            },
            configureAttributes: { try Spawn.check(posix_spawnattr_setpgroup(&$0, 0)) })
        let process = QueueProcess(group: ProcessGroup(pid: pid, registry: registry ?? ProcessGroupRegistry()), log: command.log)
        process.group.startReaper()
        return process
    }

    /// Lets a suspended process run.
    func resume() { group.signal(SIGCONT) }

    /// The process as the next daemon can recognize it; nil once it is gone.
    var identity: MergeQueuePushProcess? {
        ProcessGroupLedger.processStartTime(pid).map {
            MergeQueuePushProcess(pid: pid, startSec: $0.sec, startUsec: $0.usec, bootTime: ProcessGroupLedger.currentBootTime())
        }
    }

    static func size(of log: URL) -> Int64 {
        var info = stat()
        return stat(log.path, &info) == 0 ? Int64(info.st_size) : 0
    }

    /// Keeps the last `limit` bytes of a log nobody writes any more, from a line start.
    static func cut(_ log: URL, to limit: Int64) {
        guard size(of: log) > limit, let handle = try? FileHandle(forReadingFrom: log) else { return }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > UInt64(limit), (try? handle.seek(toOffset: end - UInt64(limit))) != nil,
              var data = try? handle.readToEnd() else { return }
        if let newline = data.firstIndex(of: 0x0A), newline < data.endIndex - 1 { data = data[(newline + 1)...] }
        do {
            try data.write(to: log, options: .atomic)
            chmod(log.path, 0o600)
        } catch {
            // As it was: the next landing tries again.
        }
    }

    /// When something was last written to `log`; nil without one.
    static func lastWrite(to log: URL) -> Date? {
        var info = stat()
        guard stat(log.path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
    }

    /// The log's last `limit` bytes, from a line start when cut.
    static func tail(of log: URL, limit: Int = 8 * 1024) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > 0 else { return nil }
        let start = end > UInt64(limit) ? end - UInt64(limit) : 0
        guard (try? handle.seek(toOffset: start)) != nil, var data = try? handle.readToEnd() else { return nil }
        if start > 0, let newline = data.firstIndex(of: 0x0A), newline < data.endIndex - 1 { data = data[(newline + 1)...] }
        return String(decoding: data, as: UTF8.self)
    }
}

extension MergeQueuePushProcess {
    /// Whether this very process still runs: same boot, id and start time.
    var isRunning: Bool {
        guard bootTime != 0, bootTime == ProcessGroupLedger.currentBootTime(), pid > 1,
              let live = ProcessGroupLedger.processStartTime(pid) else { return false }
        return live.sec == startSec && live.usec == startUsec
    }

    /// Ends its group, only while the process is still the one recorded.
    func kill() {
        if isRunning { Darwin.kill(-pid, SIGKILL) }
    }
}

/// Ends a command that shows no sign of life (ADR 0061): `limit` with no output and no build job of its checkout. Time on
/// `clock`; production's stops while the Mac sleeps.
struct StallWatch: Sendable {
    static let limit: Duration = .seconds(30 * 60)
    static let interval: Duration = .seconds(60)

    enum End: Sendable, Equatable {
        /// The exit code; `128+n` for a signal.
        case exited(Int32)
        case stalled
        case cancelled
    }

    let clock: any Clock<Duration>
    /// Whether a build of the checkout is queued or running (asked once per `interval`).
    let isBuilding: @Sendable () async -> Bool

    private enum Beat { case exited(Termination), tick }

    /// Returns at the exit, at the stall or at the caller's cancellation; never signals the process.
    func wait(for process: QueueProcess) async -> End {
        let (beats, sink) = AsyncStream<Beat>.makeStream()
        // Unstructured: neither ends with a cancelled caller, who must not wait for a push it leaves running.
        Task { sink.yield(.exited(await process.group.waitForExit())) }
        let ticker = Task { [clock] in
            while (try? await clock.sleep(for: Self.interval)) != nil { sink.yield(.tick) }
        }
        defer {
            ticker.cancel()
            sink.finish()
        }
        var quiet = Quiet(log: process.log, clock: clock)
        for await beat in beats {
            switch beat {
            case .exited(.exited(let code)): return .exited(code)
            case .exited(.signaled(let signal)): return .exited(128 + signal)
            case .tick: if await quiet.isOver(isBuilding) { return .stalled }
            }
        }
        return .cancelled
    }

    /// How long a log hasn't grown and no build ran.
    struct Quiet {
        private let log: URL
        private let clock: any Clock<Duration>
        private var size: Int64
        private var elapsed: @Sendable () -> Duration

        init(log: URL, clock: any Clock<Duration>) {
            self.log = log
            self.clock = clock
            size = QueueProcess.size(of: log)
            elapsed = clock.stopwatch()
        }

        mutating func isOver(_ isBuilding: @Sendable () async -> Bool) async -> Bool {
            let now = QueueProcess.size(of: log)
            let building = await isBuilding()
            if now != size || building {
                size = now
                elapsed = clock.stopwatch()
                return false
            }
            return elapsed() >= StallWatch.limit
        }
    }
}
