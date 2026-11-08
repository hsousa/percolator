import Darwin
import Dispatch
import Foundation
import Synchronization

/// How the watchdog sees the child's output (activity): fd 1/2 that are ttys or regular files are watched by `fstat`
/// (size/mtime); pipes and sockets get an interposed pipe that `OutputRelay` forwards to the original fd, counting bytes.
/// fd 1 and 2 on the same pipe share one relay (dup'd to both: order between them is kept).
final class OutputMonitor: Sendable {
    let relays: [OutputRelay]
    private let statted: [Int32]

    private init(relays: [OutputRelay], statted: [Int32]) {
        self.relays = relays
        self.statted = statted
    }

    /// Classifies our fds 1 and 2 (those `open`); interposes pipes/sockets only when `interpose` (idle watchdog on).
    static func make(open: [Int32], interpose: Bool) -> OutputMonitor {
        var relays: [OutputRelay] = []
        var statted: [Int32] = []
        var piped: [(fd: Int32, dev: dev_t, ino: ino_t)] = []
        for fd in [Int32(1), 2] where open.contains(fd) {
            var info = stat()
            guard fstat(fd, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFREG: statted.append(fd)
            case S_IFCHR where isatty(fd) == 1: statted.append(fd)
            case S_IFIFO, S_IFSOCK:
                guard interpose else { continue }
                if let shared = piped.first(where: { $0.dev == info.st_dev && $0.ino == info.st_ino }),
                   let relay = relays.first(where: { $0.destination == shared.fd }) {
                    relay.targets.withLock { $0.append(fd) }
                } else if let relay = OutputRelay(destination: fd) {
                    relays.append(relay)
                    piped.append((fd, info.st_dev, info.st_ino))
                }
            default: continue
            }
        }
        return OutputMonitor(relays: relays, statted: statted)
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

/// One interposed pipe: the child writes `writeFd` (dup'd onto `targets`); a thread forwards everything to our
/// `destination` fd, counting bytes. When forwarding ends (EOF, destination gone, or `finish`) the read end is closed,
/// so a writer left (a daemonized grandchild, or the child after our reader went away) gets EPIPE/SIGPIPE as it would
/// have without the relay.
final class OutputRelay: Sendable {
    let destination: Int32
    let writeFd: Int32
    let targets: Mutex<[Int32]>
    let bytes = Atomic<Int64>(0)
    private let readFd: Int32
    private let stopRead: Int32
    private let stopWrite: Int32
    private let done = DispatchSemaphore(value: 0)
    private let state = Mutex<(started: Bool, finished: Bool)>((false, false))

    init?(destination: Int32) {
        guard let (read, write) = Self.pipeAbove2() else { return nil }
        guard let (stopRead, stopWrite) = Self.pipeAbove2() else {
            _ = Darwin.close(read)
            _ = Darwin.close(write)
            return nil
        }
        self.destination = destination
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
