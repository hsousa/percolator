import Darwin
import Foundation
import PercolatorProtocol
import Synchronization

/// One running browser host (#322): NDJSON lines both ways.
protocol BrowserHostConnection: Sendable {
    /// Lines from the host, finished when the host process or socket ends.
    var incoming: AsyncStream<Data> { get }
    /// Called concurrently (one write per request): must serialize whole lines and honour task cancellation (the client
    /// cancels a write past its `writeTimeout` and terminates the host).
    func write(_ line: Data) async throws
    /// SIGTERM, then SIGKILL after `killAfter`; returns when the process is gone.
    func terminate(killAfter: Duration) async
}

/// Starts a browser host (production: the bundled app over a Unix socket; tests: `FakeBrowserHost`).
protocol BrowserHostLaunching: Sendable {
    func launch() async throws -> any BrowserHostConnection
}

enum BrowserHostStatus: Sendable, Equatable {
    case stopped, running, restarting, fused
}

enum BrowserHostError: Error, Equatable, Sendable {
    /// Not installed / launch failed / crashed / timed out / stopped.
    case unavailable(String)
    case fused
    /// `BrowserHostClient.maxTabs` live tabs.
    case tabLimit
    case unknownTab(String)
    /// The host answered code "blocked" (page policy).
    case blocked(String)
    case host(code: String, message: String)
}

struct BrowserHostTabInfo: Sendable, Equatable {
    var id: String
    var url: String
    var width: Int
    var height: Int
    /// The host's origin for the tab (`createTab`, then `navigate(origin:)`, history `origin`, any `cdp` = agent);
    /// sent in every `tab.create` incl. replays.
    var origin: BrowserNavigationOrigin = .person
}

/// Who asked for a navigation: the host blocks loopback/LAN targets only for `agent`.
enum BrowserNavigationOrigin: String, Sendable, Equatable {
    case agent, person
}

// MARK: - Production launcher

/// Starts the bundled host app and connects to its Unix socket (#322). Daemon only: never started by the app that views it.
/// `launch()` is bounded by `connectTimeout` (the client relies on it) and leaves no process behind when it throws.
struct UnixSocketHostLauncher: BrowserHostLaunching {
    let appURL: URL
    let socketURL: URL
    let profileURL: URL
    let connectTimeout: Duration
    /// Host stdout lines, then its exit and stderr tail (`<PercolatorHome>/logs/browser-host.log`); nil = discarded.
    let logURL: URL?
    /// Test seams: `HostLog.maxBytes`, `UnixSocketHostConnection.defaultStuckWriteLimit`.
    let logLimit: off_t
    let stuckWriteLimit: Duration

    static let pollInterval: Duration = .milliseconds(50)
    /// SIGTERM → SIGKILL grace when a launch fails after the process started.
    static let failedLaunchGrace: Duration = .seconds(2)

    init(
        appURL: URL, socketURL: URL, profileURL: URL, connectTimeout: Duration = .seconds(15), logURL: URL? = nil,
        logLimit: off_t = HostLog.maxBytes, stuckWriteLimit: Duration = UnixSocketHostConnection.defaultStuckWriteLimit
    ) {
        self.appURL = appURL
        self.socketURL = socketURL
        self.profileURL = profileURL
        self.connectTimeout = connectTimeout
        self.logURL = logURL
        self.logLimit = logLimit
        self.stuckWriteLimit = stuckWriteLimit
    }

    /// The daemon's launcher: socket `<home>/run/browser-host.sock`, profile `<home>/browser-profile`, log
    /// `<home>/logs/browser-host.log`; `home` = `PercolatorHome.root()` (Debug `~/.percolator-dev`, Release `~/.percolator`).
    /// A socket path over `PercolatorHome.maxSocketPathBytes` (long `PERCOLATOR_HOME`) fails `launch()` `.unavailable`.
    static func standard(home: URL = PercolatorHome.root(), appURL: URL) -> UnixSocketHostLauncher {
        UnixSocketHostLauncher(appURL: appURL,
                               socketURL: home.appending(path: "run").appending(path: "browser-host.sock"),
                               profileURL: home.appending(path: "browser-profile", directoryHint: .isDirectory),
                               logURL: home.appending(path: "logs").appending(path: "browser-host.log"))
    }

    /// The bundle's current build, re-read per call: pass as `BrowserHostClient(bundledBuild:)`.
    var bundledBuild: @Sendable () -> String? { BrowserHostLocation.buildProvider(of: appURL) }

    func launch() async throws -> any BrowserHostConnection {
        let path = socketURL.path
        guard path.utf8.count <= PercolatorHome.maxSocketPathBytes else {
            throw BrowserHostError.unavailable("socket path too long (\(path.utf8.count) > \(PercolatorHome.maxSocketPathBytes) bytes)")
        }
        let executable = BrowserHostLocation.executable(in: appURL)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw BrowserHostError.unavailable("not installed") }
        try HostSocketFiles.prepareDirectory(socketURL.deletingLastPathComponent())
        try HostSocketFiles.removeStaleSocket(path)
        try HostSocketFiles.prepareDirectory(profileURL)
        let configuration = ProcessConfiguration(
            executable: executable, arguments: ["--socket", path, "--profile", profileURL.path],
            environment: ["HOME": FileManager.default.homeDirectoryForCurrentUser.path], currentDirectory: URL(fileURLWithPath: "/"))
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, maxLineLength: HostLog.maxLineLength)
        } catch {
            throw BrowserHostError.unavailable("launch failed")
        }
        let logDrained = HostLog.drain(process, to: logURL, maxBytes: logLimit)
        do {
            let fd = try await connect(path, process: process)
            return UnixSocketHostConnection(fd: fd, process: process, stuckWriteLimit: stuckWriteLimit, logDrained: logDrained)
        } catch {
            await process.terminate(grace: Self.failedLaunchGrace)
            throw error
        }
    }

    /// Polls every `pollInterval` until the host listens, it exits, or `connectTimeout` passes. Cancellable.
    private func connect(_ path: String, process: ManagedProcess) async throws -> Int32 {
        let deadline = ContinuousClock.now + connectTimeout
        while true {
            if let fd = try HostSocketFiles.connect(path) { return fd }
            if process.termination != nil { throw BrowserHostError.unavailable("host exited before listening") }
            let left = deadline - .now
            if left <= .zero { throw BrowserHostError.unavailable("connect timed out") }
            try await Task.sleep(for: min(Self.pollInterval, left))
        }
    }
}

/// Run/profile directories and the socket file: never follows a symlink (`lstat`), refuses what isn't ours.
enum HostSocketFiles {
    static let bufferBytes: Int32 = 1 << 20

    /// Creates `url` 0700 if missing (parents as needed); refuses an existing one that is not a directory owned by us
    /// with mode exactly 0700 (a symlink included).
    static func prepareDirectory(_ url: URL) throws {
        let path = url.path
        var info = stat()
        if lstat(path, &info) != 0 {
            guard errno == ENOENT else { throw BrowserHostError.unavailable("cannot inspect \(path)") }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if mkdir(path, 0o700) == 0 {
                // The umask may have narrowed it; fix the mode on the directory itself, never through a link.
                let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if fd >= 0 {
                    _ = fchmod(fd, 0o700)
                    close(fd)
                }
            } else if errno != EEXIST {
                throw BrowserHostError.unavailable("cannot create \(path)")
            }
            guard lstat(path, &info) == 0 else { throw BrowserHostError.unavailable("cannot inspect \(path)") }
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else {
            throw BrowserHostError.unavailable("insecure directory \(path) (must be ours, 0700, not a link)")
        }
    }

    /// Removes a leftover socket file at `path` when it is a socket owned by us; anything else there is refused.
    static func removeStaleSocket(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw BrowserHostError.unavailable("cannot inspect \(path)")
        }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else {
            throw BrowserHostError.unavailable("\(path) is not our socket")
        }
        guard unlink(path) == 0 || errno == ENOENT else { throw BrowserHostError.unavailable("cannot remove \(path)") }
    }

    /// One non-blocking connect attempt: the connected descriptor (non-blocking, CLOEXEC, no SIGPIPE), or nil when
    /// nothing listens yet. Throws when the listener belongs to another user (the host also checks us: `LOCAL_PEERCRED`).
    static func connect(_ path: String) throws -> Int32? {
        // CLOEXEC under the spawn gate: a descriptor leaked into a concurrent child would keep the host's peer open.
        let fd: Int32 = SpawnGate.withLock {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            return fd
        }
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        var size = bufferBytes
        let optionLength = socklen_t(MemoryLayout<Int32>.size)
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, optionLength)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, optionLength)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, optionLength)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.prefix($0.count - 1)) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if result != 0 {
            guard errno == EINPROGRESS, connected(fd) else {
                close(fd)
                return nil
            }
        }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            close(fd)
            throw BrowserHostError.unavailable("socket peer is not us")
        }
        return fd
    }

    /// An in-progress connect finished within 100 ms without error.
    private static func connected(_ fd: Int32) -> Bool {
        var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&poller, 1, 100) == 1 else { return false }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0
    }
}

/// Appends the host's stdout (whole lines) and, at exit, its termination and stderr tail to the log. Always drains
/// stdout, log or not, so the host never blocks on it.
enum HostLog {
    static let maxLineLength = 64 * 1024
    /// A log past this at launch starts over.
    static let maxBytes: off_t = 8 << 20

    /// The returned task ends once the exit (and stderr tail) is written and the log closed.
    @discardableResult
    static func drain(_ process: ManagedProcess, to url: URL?, maxBytes: off_t = maxBytes) -> Task<Void, Never> {
        let fd = url.map { Self.open($0, maxBytes: maxBytes) } ?? -1
        return Task.detached {
            for await output in process.output {
                if case var .line(data) = output, fd >= 0 {
                    data.append(UInt8(ascii: "\n"))
                    Self.write(fd, data)
                }
            }
            let termination = await process.waitForExit()
            guard fd >= 0 else { return }
            let stderr = process.stderrText
            Self.write(fd, Data("[browser host \(process.pid) ended: \(termination)]\n".utf8))
            if !stderr.isEmpty { Self.write(fd, Data("[stderr tail]\n\(stderr)\n".utf8)) }
            close(fd)
        }
    }

    private static func open(_ url: URL, maxBytes: off_t) -> Int32 {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return -1 }
        var info = stat()
        if fstat(fd, &info) == 0, info.st_size > maxBytes { _ = ftruncate(fd, 0) }
        return fd
    }

    private static func write(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return }
                offset += written
            }
        }
    }
}

/// A connected host: socket lines in (`LineSplitter`, `BrowserHostCodec.maxLine`; an oversize line ends the stream),
/// whole lines out (one writer at a time, FIFO), the stream also ends when the host process exits.
final class UnixSocketHostConnection: BrowserHostConnection {
    let incoming: AsyncStream<Data>
    private let socket: HostSocket
    private let process: ManagedProcess
    private let buffer: OutputBuffer
    private let gate = LineGate()
    private let logDrained: Task<Void, Never>?
    /// A write that makes no progress this long fails (the host stopped reading) even if never cancelled.
    static let defaultStuckWriteLimit: Duration = .seconds(10)
    let stuckWriteLimit: Duration

    /// `onReaderExit` (test seam) runs on the reader thread once it has closed the descriptor.
    init(
        fd: Int32, process: ManagedProcess, stuckWriteLimit: Duration = defaultStuckWriteLimit, logDrained: Task<Void, Never>? = nil,
        onReaderExit: (@Sendable () -> Void)? = nil
    ) {
        let socket = HostSocket(fd: fd)
        // Backpressure: the reader thread stops reading once a line's worth is waiting unread.
        let buffer = OutputBuffer(highWater: BrowserHostCodec.maxLine)
        self.socket = socket
        self.process = process
        self.buffer = buffer
        self.stuckWriteLimit = stuckWriteLimit
        self.logDrained = logDrained
        incoming = AsyncStream(unfolding: {
            while let output = await buffer.next() {
                if case let .line(data) = output { return data }
            }
            return nil
        }, onCancel: { buffer.cancel() })
        Thread.detachNewThread {
            socket.readLines(into: buffer)
            onReaderExit?()
        }
        let group = process.group
        Task.detached {
            _ = await group.waitForExit()
            socket.shutdown()
        }
    }

    deinit {
        socket.shutdown()
        // Nobody can take `incoming` any more: a reader blocked in `push` (unread lines past high water) must wake to exit.
        // Releasing the unfolding stream also runs its onCancel; this doesn't depend on that.
        buffer.cancel()
    }

    /// Test seams: bytes read and not yet taken from `incoming`; writers waiting behind the current one.
    var bufferedBytes: Int { buffer.bufferedBytes }
    var queuedWriters: Int { gate.waiterCount }

    /// Returns once the host's exit and stderr tail are in the log (immediately without a log). Test seam.
    func logFlushed() async {
        await logDrained?.value
    }

    func write(_ line: Data) async throws {
        guard !line.isEmpty else { return }
        try await gate.acquire()
        defer { gate.release() }
        var offset = 0
        var pause: Duration = .milliseconds(1)
        var stalledSince: ContinuousClock.Instant?
        do {
            while offset < line.count {
                try Task.checkCancellation()
                let written = try socket.send(line, from: offset)
                if written > 0 {
                    offset += written
                    pause = .milliseconds(1)
                    stalledSince = nil
                    continue
                }
                let now = ContinuousClock.now
                if let stalledSince, now - stalledSince >= stuckWriteLimit { throw BrowserHostError.unavailable("write stalled") }
                if stalledSince == nil { stalledSince = now }
                try await Task.sleep(for: pause)
                pause = min(pause * 2, .milliseconds(20))
            }
        } catch {
            // Half a line would corrupt every later one: the connection is over.
            if offset > 0 { socket.shutdown() }
            throw error
        }
    }

    /// SIGTERM to the host alone (it closes its tabs, flushes cookies, unlinks the socket; its helpers exit with it), up to
    /// `killAfter`; then the group: TERM + KILL at once if the host is still there, else TERM + KILL after `killAfter` for
    /// stragglers. Not a group SIGTERM first: that kills the network service and GPU helpers under the host, its cookie
    /// flush waits out its 2 s timeout and a 2 s `killAfter` SIGKILLs it, leaving the socket file (measured, real host).
    func terminate(killAfter: Duration) async {
        socket.shutdown()
        process.group.signalLeader(SIGTERM) // under the group's lock: never a reaped (reusable) pid
        let deadline = ContinuousClock.now + killAfter
        while process.termination == nil, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await process.terminate(grace: process.termination == nil ? .zero : killAfter)
    }
}

/// The socket descriptor. Only the reader thread closes it (after `shutdown` or EOF wakes it); writers use it under the
/// lock and see -1 once closed.
private final class HostSocket: Sendable {
    private struct State {
        var fd: Int32
        var shutDown = false
    }

    private let state: Mutex<State>
    private let fd: Int32

    init(fd: Int32) {
        self.fd = fd
        state = Mutex(State(fd: fd))
    }

    /// Bytes written (0 = buffer full, try later). Throws once the socket is shut down or failed.
    func send(_ data: Data, from offset: Int) throws -> Int {
        try state.withLock { state throws(BrowserHostError) -> Int in
            guard state.fd >= 0, !state.shutDown else { throw BrowserHostError.unavailable("write failed") }
            let written = data.withUnsafeBytes { Darwin.write(state.fd, $0.baseAddress! + offset, $0.count - offset) }
            if written >= 0 { return written }
            if errno == EAGAIN || errno == EINTR { return 0 }
            throw BrowserHostError.unavailable("write failed")
        }
    }

    /// Wakes the reader (it then closes the descriptor); idempotent.
    func shutdown() {
        state.withLock { state in
            guard state.fd >= 0, !state.shutDown else { return }
            state.shutDown = true
            _ = Darwin.shutdown(state.fd, SHUT_RDWR)
        }
    }

    /// Reader thread: blocks in `poll` for the connection's life.
    func readLines(into buffer: OutputBuffer) {
        let maxLine = BrowserHostCodec.maxLine
        var splitter = LineSplitter(maxLineLength: maxLine)
        var chunk = [UInt8](repeating: 0, count: 256 * 1024)
        /// Bytes since the last newline: an endless line ends the stream without waiting for its newline.
        var open = 0
        reading: while true {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&poller, 1, -1) < 0 {
                if errno == EINTR { continue }
                break
            }
            let count = read(fd, &chunk, chunk.count)
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                break
            }
            guard count > 0 else { break }
            let bytes = Data(chunk[0 ..< count])
            for output in splitter.append(bytes) {
                guard case .line = output else { break reading }
                buffer.push(output)
            }
            if let newline = bytes.lastIndex(of: 0x0A) { open = bytes.endIndex - newline - 1 } else { open += count }
            if open > maxLine { break }
        }
        state.withLock { state in
            if !state.shutDown { _ = Darwin.shutdown(state.fd, SHUT_RDWR) }
            close(state.fd)
            state.fd = -1
            state.shutDown = true
        }
        buffer.finish()
    }
}

/// FIFO async mutex for whole-line writes; a waiter cancelled before its turn leaves with `CancellationError`.
private final class LineGate: Sendable {
    private struct State {
        var held = false
        var next: UInt64 = 0
        var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, any Error>)] = []
    }

    private let state = Mutex(State())

    var waiterCount: Int { state.withLock { $0.waiters.count } }

    func acquire() async throws {
        let ticket = state.withLock { state -> UInt64 in
            state.next += 1
            return state.next
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enum Outcome { case acquired, queued, cancelled }
                // Checked and queued in one step: a release between the two would otherwise strand the waiter.
                let outcome = state.withLock { state -> Outcome in
                    if Task.isCancelled { return .cancelled }
                    if !state.held {
                        state.held = true
                        return .acquired
                    }
                    state.waiters.append((ticket, continuation))
                    return .queued
                }
                switch outcome {
                case .acquired: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .queued: break
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                guard let index = state.waiters.firstIndex(where: { $0.id == ticket }) else { return nil }
                return state.waiters.remove(at: index).continuation
            }
            waiter?.resume(throwing: CancellationError())
        }
    }

    func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, any Error>? in
            guard !state.waiters.isEmpty else {
                state.held = false
                return nil
            }
            return state.waiters.removeFirst().continuation
        }
        next?.resume()
    }
}
