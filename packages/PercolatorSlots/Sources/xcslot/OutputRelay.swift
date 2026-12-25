import Darwin
import Dispatch
import Foundation
import Slots
import Synchronization

/// How the watchdog sees the child's output (activity): fd 1/2 that are ttys or regular files are watched by `fstat`
/// (size/mtime); pipes and sockets get an interposed pipe that `OutputRelay` forwards to the original fd, counting bytes.
/// fd 1 and 2 on the same pipe share one relay (dup'd to both: order between them is kept). Relays record the output
/// in one `OutputLog` (hang report: last lines, unfinished tests); regular files are read back (tail) at capture, from
/// their size at `make` on (an appended-to log's earlier lines are not this run's).
final class OutputMonitor: Sendable {
    let relays: [OutputRelay]
    private let statted: [Int32]
    let files: [(fd: Int32, startSize: Int64)]
    /// Fds 1 and 2 both relayed or regular files: nothing the child printed went uncaptured.
    let capturesAll: Bool
    private let log: SharedOutputLog

    private init(
        relays: [OutputRelay], statted: [Int32], files: [(fd: Int32, startSize: Int64)], capturesAll: Bool, log: SharedOutputLog
    ) {
        self.relays = relays
        self.statted = statted
        self.files = files
        self.capturesAll = capturesAll
        self.log = log
    }

    /// Classifies our fds 1 and 2 (those `open`); interposes pipes/sockets only when `interpose` (idle watchdog on).
    /// Relayed bytes also go to `timeline`.
    static func make(open: [Int32], interpose: Bool, timeline: TimelineRecorder? = nil) -> OutputMonitor {
        let log = SharedOutputLog(timeline: timeline)
        var relays: [OutputRelay] = []
        var statted: [Int32] = []
        var files: [(fd: Int32, startSize: Int64)] = []
        var piped: [(fd: Int32, dev: dev_t, ino: ino_t)] = []
        var regular: [(dev: dev_t, ino: ino_t)] = []
        // A closed fd prints nothing: captured.
        var captured = Set([Int32(1), 2].filter { !open.contains($0) })
        for fd in [Int32(1), 2] where open.contains(fd) {
            var info = stat()
            guard fstat(fd, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                statted.append(fd)
                captured.insert(fd)
                if !regular.contains(where: { $0.dev == info.st_dev && $0.ino == info.st_ino }) {
                    files.append((fd, Int64(info.st_size)))
                    regular.append((info.st_dev, info.st_ino))
                }
            case S_IFCHR where isatty(fd) == 1: statted.append(fd)
            case S_IFIFO, S_IFSOCK:
                guard interpose else { continue }
                if let shared = piped.first(where: { $0.dev == info.st_dev && $0.ino == info.st_ino }),
                   let relay = relays.first(where: { $0.destination == shared.fd }) {
                    relay.targets.withLock { $0.append(fd) }
                    captured.insert(fd)
                } else if let relay = OutputRelay(destination: fd, log: log) {
                    relays.append(relay)
                    piped.append((fd, info.st_dev, info.st_ino))
                    captured.insert(fd)
                }
            default: continue
            }
        }
        return OutputMonitor(relays: relays, statted: statted, files: files, capturesAll: captured.count == 2, log: log)
    }

    /// Recent output for the hang report: what the relays recorded plus the last `OutputLog.defaultMaxBytes` of each
    /// regular-file fd 1/2 written since `make` (reopened read-only by path: fd 1/2 are usually write-only). Nil when
    /// nothing is captured (terminal, or a pipe not interposed).
    func summary() -> OutputLog.Summary? {
        guard !relays.isEmpty || !files.isEmpty else { return nil }
        var copy = log.snapshot()
        for file in files {
            if let tail = Self.fileTail(file.fd, from: file.startSize) { copy.feed(tail, source: 100 + Int(file.fd)) }
        }
        return copy.summary()
    }

    /// The file's last bytes from `start` on (from 0 when it shrank below `start`: rewritten), starting after the first
    /// newline when the byte before the read offset is not one (no partial line).
    private static func fileTail(_ fd: Int32, from start: Int64) -> [UInt8]? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &path) == 0 else { return nil }
        let reader = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard reader >= 0 else { return nil }
        defer { _ = Darwin.close(reader) }
        var info = stat()
        guard fstat(reader, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let size = Int64(info.st_size)
        let offset = max(size < start ? 0 : start, size - Int64(OutputLog.defaultMaxBytes))
        var buffer = [UInt8](repeating: 0, count: Int(size - offset))
        let count = buffer.withUnsafeMutableBytes { pread(reader, $0.baseAddress, $0.count, off_t(offset)) }
        guard count >= 0 else { return nil }
        var bytes = Array(buffer.prefix(count))
        var previous: UInt8 = 0x0A
        if offset > 0, pread(reader, &previous, 1, off_t(offset - 1)) != 1 { previous = 0 }
        if previous != 0x0A {
            guard let newline = bytes.firstIndex(of: 0x0A) else { return [] }
            bytes.removeSubrange(...newline)
        }
        return bytes
    }

    /// Whether the regular files hold `marker` anywhere in what was written since `make`: `summary()` reads only their end.
    /// nil = one can't be read.
    func filesContain(_ marker: [UInt8]) -> Bool? {
        for file in files {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(file.fd, F_GETPATH, &path) == 0 else { return nil }
            let reader = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            guard reader >= 0 else { return nil }
            defer { _ = Darwin.close(reader) }
            var info = stat()
            guard fstat(reader, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            var offset = info.st_size < file.startSize ? 0 : file.startSize
            var kept = Data()  // the end of the chunk before, for a marker across both
            var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
            while true {
                let count = buffer.withUnsafeMutableBytes { pread(reader, $0.baseAddress, $0.count, off_t(offset)) }
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { return nil }
                if count == 0 { break }
                offset += Int64(count)
                kept.append(contentsOf: buffer.prefix(count))
                if kept.range(of: Data(marker)) != nil { return true }
                kept = Data(kept.suffix(marker.count - 1))
            }
        }
        return false
    }

    /// Whether a time-limit line was seen: the relays' count is cheap (read every tick); regular-file output is only seen
    /// in the tail `summary()` re-reads, so a marker followed by more than its 64 KiB within one tick is missed there.
    func sawTimeLimit() -> Bool {
        if log.timeLimitHits > 0 { return true }
        guard !files.isEmpty else { return false }
        return (summary()?.timeLimitHits ?? 0) > 0
    }

    /// `(source, target)` dup2 pairs for the child's file actions.
    var redirections: [(source: Int32, target: Int32)] {
        relays.flatMap { relay in relay.targets.withLock { $0 }.map { (relay.writeFd, $0) } }
    }

    /// After the spawn: our copies of the write ends go (EOF once the child's tree closes them), forwarding starts.
    func childStarted() {
        for relay in relays { relay.start() }
    }

    /// Changes whenever output happened (opaque).
    func marker() -> [Int64] {
        var marker: [Int64] = []
        for fd in statted {
            var info = stat()
            if fstat(fd, &info) == 0 {
                marker += [Int64(info.st_size), Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec)]
            } else {
                marker += [-1, -1, -1]
            }
        }
        for relay in relays { marker.append(relay.bytes.load(ordering: .relaxed)) }
        return marker
    }

    /// After the child exited: forward what is readable now (never wait for an EOF a daemonized grandchild may hold).
    func finish() {
        for relay in relays { relay.finish() }
    }
}

/// The relays' common `OutputLog` (a relay thread per pipe feeds it; the watchdog thread copies it at capture).
final class SharedOutputLog: Sendable {
    private let state = Mutex(OutputLog())
    private let timeline: TimelineRecorder?

    init(timeline: TimelineRecorder? = nil) { self.timeline = timeline }

    func feed(_ data: UnsafeRawBufferPointer, source: Int) {
        state.withLock { $0.feed(data, source: source) }
        timeline?.feed(data, source: source)
    }

    func snapshot() -> OutputLog { state.withLock { $0 } }

    var timeLimitHits: Int { state.withLock { $0.timeLimitHits } }
}

/// One interposed pipe: the child writes `writeFd` (dup'd onto `targets`); a thread forwards everything to our
/// `destination` fd, counting bytes. When forwarding ends (EOF, destination gone, or `finish`) the read end is closed,
/// so a writer left (a daemonized grandchild, or the child after our reader went away) gets EPIPE/SIGPIPE as it would
/// have without the relay.
final class OutputRelay: Sendable {
    let destination: Int32
    let writeFd: Int32
    let targets: Mutex<[Int32]>
    let bytes = Atomic<Int64>(0)
    private let log: SharedOutputLog
    private let readFd: Int32
    private let stopRead: Int32
    private let stopWrite: Int32
    private let done = DispatchSemaphore(value: 0)
    private let state = Mutex<(started: Bool, finished: Bool)>((false, false))

    init?(destination: Int32, log: SharedOutputLog) {
        guard let (read, write) = Self.pipeAbove2() else { return nil }
        guard let (stopRead, stopWrite) = Self.pipeAbove2() else {
            _ = Darwin.close(read)
            _ = Darwin.close(write)
            return nil
        }
        self.destination = destination
        self.log = log
        targets = Mutex([destination])
        readFd = read
        writeFd = write
        self.stopRead = stopRead
        self.stopWrite = stopWrite
    }

    deinit {
        // Once started, the write end was closed by `start` and the read end by the forwarding thread.
        if !state.withLock({ $0.started }) {
            _ = Darwin.close(readFd)
            _ = Darwin.close(writeFd)
        }
        _ = Darwin.close(stopRead)
        _ = Darwin.close(stopWrite)
    }

    /// `pipe` with both ends `O_CLOEXEC` and above 2 (a closed standard fd slot must not be filled by our pipe).
    private static func pipeAbove2() -> (Int32, Int32)? {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        let moved = fds.map { fd -> Int32 in
            let high = fcntl(fd, F_DUPFD_CLOEXEC, 3)
            _ = Darwin.close(fd)
            return high
        }
        guard moved.allSatisfy({ $0 >= 0 }) else {
            moved.filter { $0 >= 0 }.forEach { _ = Darwin.close($0) }
            return nil
        }
        return (moved[0], moved[1])
    }

    /// After the spawn: drops our write end (the read end sees EOF once the child's tree closes its copies) and starts
    /// forwarding. Idempotent.
    func start() {
        let first = state.withLock { state in
            defer { state.started = true }
            return !state.started
        }
        guard first else { return }
        _ = Darwin.close(writeFd)
        let thread = Thread { [self] in
            forward()
            _ = Darwin.close(readFd)
            done.signal()
        }
        thread.name = "xcslot.output"
        thread.start()
    }

    /// Total time `finish` gives forwarding (what is readable now, to a possibly stalled consumer) before dropping the rest.
    static let finishWall: UInt64 = 3_000_000_000

    /// Forwards what is readable now, then stops; waits for the thread (bounded: `finishWall` plus slack). Idempotent.
    func finish() {
        let wait = state.withLock { state in
            defer { state.finished = true }
            return state.started && !state.finished
        }
        guard wait else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(stopWrite, &byte, 1)
        _ = done.wait(timeout: .now() + .nanoseconds(Int(Self.finishWall) + 2_000_000_000))
    }

    private func forward() {
        var block = sigset_t()
        sigemptyset(&block)
        sigaddset(&block, SIGPIPE)  // EPIPE instead of dying; the pending signal goes with the thread
        pthread_sigmask(SIG_BLOCK, &block, nil)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var fds = [pollfd(fd: readFd, events: Int16(POLLIN), revents: 0), pollfd(fd: stopRead, events: Int16(POLLIN), revents: 0)]
        while true {
            if poll(&fds, 2, -1) < 0 {
                if errno == EINTR { continue }
                return
            }
            if fds[1].revents != 0 {
                beginStopping()
                drain(&buffer)
                return
            }
            if fds[0].revents != 0 {
                switch readOnce(&buffer).result {
                case .data, .interrupted: continue
                case .end: return
                case .empty: break
                }
            }
        }
    }

    private enum ReadResult { case data, interrupted, empty, end }

    private func readOnce(_ buffer: inout [UInt8], limit: Int = Int.max) -> (result: ReadResult, count: Int) {
        let count = buffer.withUnsafeMutableBytes { Darwin.read(readFd, $0.baseAddress, min($0.count, limit)) }
        if count > 0 {
            bytes.add(Int64(count), ordering: .relaxed)
            buffer.withUnsafeBytes { log.feed(UnsafeRawBufferPointer(rebasing: $0.prefix(count)), source: Int(destination)) }
            let kept = buffer.withUnsafeBytes { forwardAll(UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
            return (kept ? .data : .end, count)
        }
        if count == 0 { return (.end, 0) }
        if errno == EINTR { return (.interrupted, 0) }
        return (errno == EAGAIN ? .empty : .end, 0)
    }

    /// What was readable when stopping began, within the stop deadline (a writer still producing cannot keep us busy).
    private func drain(_ buffer: inout [UInt8]) {
        _ = fcntl(readFd, F_SETFL, fcntl(readFd, F_GETFL) | O_NONBLOCK)
        var available: Int32 = 0
        guard ioctl(readFd, Self.fionread, &available) == 0 else { return }
        var remaining = Int(available)
        while remaining > 0, Self.nowNanos() < deadline.load(ordering: .relaxed) {
            let (result, count) = readOnce(&buffer, limit: remaining)
            remaining -= count
            if result == .empty || result == .end { return }
        }
    }

    private static let fionread: UInt = 0x4004_667F  // FIONREAD (a macro Swift does not import)

    private let deadline = Atomic<UInt64>(0)  // 0 = not stopping

    private static func nowNanos() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    /// Stop seen: from now on every wait for the consumer is bounded by `finishWall` in total.
    private func beginStopping() {
        _ = deadline.compareExchange(expected: 0, desired: Self.nowNanos() + Self.finishWall, ordering: .relaxed)
    }

    /// Writes all of `data` to `destination`. Waits for room (poll) and writes at most `PIPE_BUF` at a time, so a write
    /// never blocks past the poll; once stopping, gives up at the deadline. False when the destination is gone or late.
    private func forwardAll(_ data: UnsafeRawBufferPointer) -> Bool {
        var offset = 0
        while offset < data.count {
            var fds = [pollfd(fd: destination, events: Int16(POLLOUT), revents: 0), pollfd(fd: stopRead, events: Int16(POLLIN), revents: 0)]
            var limit = deadline.load(ordering: .relaxed)
            var timeout: Int32 = -1
            if limit != 0 {
                let now = Self.nowNanos()
                if now >= limit { return false }
                timeout = Int32(min((limit - now) / 1_000_000 + 1, 1000))
            }
            if poll(&fds, limit == 0 ? 2 : 1, timeout) < 0 {
                if errno == EINTR { continue }
                return false
            }
            if limit == 0, fds[1].revents != 0 {
                beginStopping()
                limit = deadline.load(ordering: .relaxed)
                continue
            }
            if fds[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { return false }
            guard fds[0].revents & Int16(POLLOUT) != 0 else { continue }
            let written = Darwin.write(destination, data.baseAddress! + offset, min(512, data.count - offset))
            if written > 0 {
                offset += written
            } else if written < 0, errno == EINTR || errno == EAGAIN {
                continue
            } else {
                return false
            }
        }
        return true
    }
}
