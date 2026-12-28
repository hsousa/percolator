import Darwin
import Foundation
import PercolatorProtocol
import Security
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
    /// A new media connection to this host (#317: auth with the launch token, then `media`). Each call opens a fresh one
    /// (the host replaces the previous). Throws when the host refuses or can't be reached.
    func openMedia() async throws -> any BrowserHostMediaConnection
}

extension BrowserHostConnection {
    func openMedia() async throws -> any BrowserHostMediaConnection {
        throw BrowserHostError.unavailable("no media channel")
    }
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
    /// The host refused this daemon's code signature (#1260, host `kPeerRefusedLine`): not a crash, never retried.
    case peerRefused
    /// `BrowserHostClient.maxTabs` live tabs.
    case tabLimit
    case unknownTab(String)
    /// The host answered code "blocked" (page policy).
    case blocked(String)
    case host(code: String, message: String)

    /// The host doesn't know the tab (or surface) named.
    var isUnknownTab: Bool {
        switch self {
        case .unknownTab: true
        case .host(let code, _): code == "unknownTab"
        default: false
        }
    }
}

struct BrowserHostTabInfo: Sendable, Equatable {
    var id: String
    var url: String
    var width: Int
    var height: Int
    /// The host's origin for the tab (`createTab`, then `navigate(origin:)`, history `origin`, any `cdp` = agent);
    /// sent in every `tab.create` incl. replays.
    var origin: BrowserNavigationOrigin = .person
    /// A local viewer shows the tab (#344): replayed as `viewer{attached:true}` after the tab's `tab.create`.
    var viewer = false
    /// What is behind and ahead of the page (#1666), as the host last said: a replay restores it.
    var back = BrowserPageHistory.none
    var forward = BrowserPageHistory.none
}

/// Who asked for a navigation: the host blocks loopback/LAN targets only for `agent`.
enum BrowserNavigationOrigin: String, Codable, Sendable, Equatable {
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
    /// Appended after the fixed arguments (launch-time checks, #339). Never `--socket`/`--profile`/`--token-fd`.
    let extraHostArguments: [String]
    /// Test seam: the clock reading behind every launch deadline (sleeps stay real).
    let now: @Sendable () -> ContinuousClock.Instant
    /// Vets each connected socket before the token goes out (#483). Test seam: rigs bind the listener in-process.
    let peerCheck: HostPeerCheck

    static let pollInterval: Duration = .milliseconds(50)
    /// SIGTERM → SIGKILL grace when a launch fails after the process started.
    static let failedLaunchGrace: Duration = .seconds(2)

    init(
        appURL: URL, socketURL: URL, profileURL: URL, connectTimeout: Duration = .seconds(15), logURL: URL? = nil,
        logLimit: off_t = HostLog.maxBytes, stuckWriteLimit: Duration = UnixSocketHostConnection.defaultStuckWriteLimit,
        extraHostArguments: [String] = [], now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        peerCheck: HostPeerCheck = .spawnedHost
    ) {
        self.now = now
        self.peerCheck = peerCheck
        self.appURL = appURL
        self.socketURL = socketURL
        self.profileURL = profileURL
        self.connectTimeout = connectTimeout
        self.logURL = logURL
        self.logLimit = logLimit
        self.stuckWriteLimit = stuckWriteLimit
        self.extraHostArguments = extraHostArguments
    }

    /// The daemon's launcher: socket `<home>/run/browser-host.sock`, profile `<home>/browser-profile`, log
    /// `<home>/logs/browser-host.log`; `home` = `PercolatorHome.root()` (Debug `~/.percolator-dev`, Release `~/.percolator`).
    /// A socket path over `PercolatorHome.maxSocketPathBytes` (long `PERCOLATOR_HOME`) fails `launch()` `.unavailable`.
    static func standard(home: URL = PercolatorHome.root(), appURL: URL) -> UnixSocketHostLauncher {
        UnixSocketHostLauncher(appURL: appURL,
                               socketURL: home.appending(path: "run").appending(path: "browser-host.sock"),
                               profileURL: home.appending(path: "browser-profile", directoryHint: .isDirectory),
                               logURL: home.appending(path: "logs").appending(path: "browser-host.log"),
                               extraHostArguments: debugExtraArguments(environment: ProcessInfo.processInfo.environment))
    }

    /// Debug builds only: the whitespace-split `PERCOLATOR_BROWSER_HOST_EXTRA_ARGS` (empty pieces dropped); release always `[]`.
    static func debugExtraArguments(environment: [String: String]) -> [String] {
        #if DEBUG
        (environment["PERCOLATOR_BROWSER_HOST_EXTRA_ARGS"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        #else
        []
        #endif
    }

    /// `extraHostArguments` minus anything that would set `--socket`, `--profile` or `--token-fd` again (the host's
    /// `ParseArgs` keeps the LAST occurrence) or open DevTools outside the host's page policy (`--remote-debugging-port`,
    /// `--remote-debugging-pipe`, `--remote-allow-origins`): `--flag=v` forms, and the bare flag together with the next
    /// argument (its value, if any). Also drops the Chromium switches that turn the helper sandbox off or run web
    /// content outside the sandboxed helpers (#343, `sandboxOffSwitches`; the host refuses them with exit 64): `--x`,
    /// `-x` (Chromium accepts one dash), each with or without `=v`, only that argument (Chromium values are `=` only).
    static func sanitizedExtras(_ extras: [String]) -> [String] {
        let reserved = ["--socket", "--profile", "--token-fd", "--remote-debugging-port", "--remote-debugging-pipe",
                        "--remote-allow-origins"]
        var result: [String] = []
        var index = 0
        while index < extras.count {
            let argument = extras[index]
            index += 1
            if isSandboxOffSwitch(argument) { continue }
            if reserved.contains(where: { argument.hasPrefix($0 + "=") }) { continue }
            if reserved.contains(argument) {
                index += 1  // the host takes the next argument as its value
                continue
            }
            result.append(argument)
        }
        return result
    }

    /// = host `launch_switches.cc` `ForbiddenSwitches()` (keep in sync).
    static let sandboxOffSwitches: Set<String> = ["no-sandbox", "disable-gpu-sandbox", "disable-setuid-sandbox",
                                                  "single-process", "in-process-gpu", "renderer-cmd-prefix",
                                                  "utility-cmd-prefix", "gpu-launcher", "browser-subprocess-path"]

    static func isSandboxOffSwitch(_ argument: String) -> Bool {
        guard argument.hasPrefix("-") else { return false }
        let name = argument.dropFirst(argument.hasPrefix("--") ? 2 : 1).prefix { $0 != "=" }
        return sandboxOffSwitches.contains(String(name))
    }

    /// The bundle's current build, re-read per call: pass as `BrowserHostClient(bundledBuild:)`.
    var bundledBuild: @Sendable () -> String? { BrowserHostLocation.buildProvider(of: appURL) }

    /// Where each spawned host is recorded for `BrowserHostReaper` (#319; next to the socket, in the 0700 run dir).
    var pidFileURL: URL { socketURL.deletingLastPathComponent().appending(path: BrowserHostReaper.fileName) }

    /// The host's exit codes (`helpers/browser-host` `kExitUsage` / `kExitLocked`).
    static let exitMisconfigured: Int32 = 64
    static let exitLocked: Int32 = 75
    /// The host's descriptor for the token pipe (`--token-fd`).
    static let tokenFD: Int32 = 3

    func launch() async throws -> any BrowserHostConnection {
        let path = socketURL.path
        guard path.utf8.count <= PercolatorHome.maxSocketPathBytes else {
            throw BrowserHostError.unavailable("socket path too long (\(path.utf8.count) > \(PercolatorHome.maxSocketPathBytes) bytes)")
        }
        let executable = BrowserHostLocation.executable(in: appURL)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw BrowserHostError.unavailable("not installed") }
        try HostSocketFiles.prepareDirectory(socketURL.deletingLastPathComponent())
        try HostSocketFiles.prepareDirectory(profileURL)
        // One deadline for the whole launch: probe retries, spawn retries (exit 75), connect and auth.
        let deadline = now() + connectTimeout
        /// Another host was seen (live socket or exit 75): running out of time then means "already running".
        var contended = false
        while true {
            // A live host (e.g. one still quitting, which holds lock + socket for up to 5 s) or a spawn that lost the
            // instance lock: retry until the deadline.
            if try HostSocketFiles.probeSocket(path) == .live {
                try await Self.pause(until: deadline, now: now)
                contended = true
                continue
            }
            do {
                switch try await attempt(executable: executable, path: path, deadline: deadline) {
                case let .connected(connection): return connection
                case .locked:
                    contended = true
                    try await Self.pause(until: deadline, now: now)
                }
            } catch BrowserHostError.unavailable("connect timed out") where contended {
                throw BrowserHostError.unavailable("host already running")
            }
        }
    }

    private enum Attempt {
        case connected(UnixSocketHostConnection)
        /// The host exited 75: another host holds the instance lock.
        case locked
    }

    /// One spawn: token pipe, process, connect, auth. Leaves no process or descriptor behind when it throws.
    private func attempt(executable: URL, path: String, deadline: ContinuousClock.Instant) async throws -> Attempt {
        let token = try HostToken.make()
        let tokenRead = try HostToken.pipe(token)
        let configuration = ProcessConfiguration(
            executable: executable,
            arguments: ["--socket", path, "--profile", profileURL.path, "--token-fd", String(Self.tokenFD)]
                + Self.sanitizedExtras(extraHostArguments),
            environment: ["HOME": FileManager.default.homeDirectoryForCurrentUser.path], currentDirectory: URL(fileURLWithPath: "/"),
            inheritedFDs: [Self.tokenFD: tokenRead])
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, maxLineLength: HostLog.maxLineLength)
            close(tokenRead)
            // Before connecting: a daemon dying mid-launch still leaves the record for the next start's reap.
            BrowserHostReaper.record(pid: process.pid, to: pidFileURL)
        } catch {
            close(tokenRead)
            throw BrowserHostError.unavailable("launch failed")
        }
        let logDrained = HostLog.drain(process, to: logURL, maxBytes: logLimit)
        // Right after the spawn, so the start time is the host's; a host already exited and reaped here fails closed.
        let isHost = peerCheck.forHost(process.pid)
        do {
            guard let fd = try await connect(path, process: process, deadline: deadline) else {
                await process.terminate(grace: .zero) // exited already: reaps stragglers of its group
                return .locked
            }
            guard isHost(fd) else {
                close(fd)
                throw HostPeerCheck.notTheHost
            }
            let pending: Data
            do {
                pending = try await HostAuth.authenticate(fd, token: token, deadline: deadline, now: now)
            } catch {
                close(fd)
                throw error
            }
            return .connected(UnixSocketHostConnection(fd: fd, process: process, stuckWriteLimit: stuckWriteLimit,
                                                       logDrained: logDrained, pending: pending,
                                                       media: .init(socketPath: path, token: token, isHost: isHost), now: now))
        } catch {
            await process.terminate(grace: Self.failedLaunchGrace)
            throw error
        }
    }

    /// Polls every `pollInterval` until the host listens (its fd), it exits (nil for exit 75, else throws), or the deadline
    /// passes. Cancellable.
    private func connect(_ path: String, process: ManagedProcess, deadline: ContinuousClock.Instant) async throws -> Int32? {
        while true {
            if let fd = try HostSocketFiles.connect(path) { return fd }
            switch process.termination {
            case .exited(Self.exitLocked): return nil
            case .exited(Self.exitMisconfigured): throw BrowserHostError.unavailable("host misconfigured")
            case .some: throw BrowserHostError.unavailable("host exited before listening")
            case nil: break
            }
            let left = deadline - now()
            if left <= .zero { throw BrowserHostError.unavailable("connect timed out") }
            try await Task.sleep(for: min(Self.pollInterval, left))
        }
    }

    /// Waits one poll interval before the next probe/spawn, or throws "host already running" past the deadline.
    private static func pause(until deadline: ContinuousClock.Instant, now: @Sendable () -> ContinuousClock.Instant) async throws {
        let left = deadline - now()
        if left <= .zero { throw BrowserHostError.unavailable("host already running") }
        try await Task.sleep(for: min(pollInterval, left))
    }
}

/// The per-launch secret (#341): 32 random bytes as 64 lowercase hex, handed to the host on a pipe (never argv/env/logs).
enum HostToken {
    static let byteCount = 32

    /// `random` = test seam (`SecRandomCopyBytes`); its failure fails the launch.
    static func make(random: (inout [UInt8]) -> Int32 = { SecRandomCopyBytes(kSecRandomDefault, $0.count, &$0) }) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        guard random(&bytes) == errSecSuccess else { throw BrowserHostError.unavailable("token generation failed") }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Minimum descriptor for the read end: never stdio or the child's target fd 3, so `inheritedFDs` can't collide.
    static let minimumReadFD: Int32 = 16

    /// A pipe holding `token` + "\n" with its write end already closed: the read end (CLOEXEC, ≥ `minimumReadFD`),
    /// owned by the caller. `write` = test seam (gets the bytes and both ends); its failure fails the launch, both ends closed.
    static func pipe(_ token: String, write: (_ bytes: [UInt8], _ read: Int32, _ write: Int32) -> Bool = { bytes, _, fd in writeAll(fd, bytes) }) throws -> Int32 {
        // Both ends CLOEXEC and the read end moved up under the spawn gate: no concurrent spawn inherits either.
        let ends: (read: Int32, write: Int32)? = SpawnGate.withLock {
            var fds: [Int32] = [-1, -1]
            guard Darwin.pipe(&fds) == 0 else { return nil }
            let read = fcntl(fds[0], F_DUPFD_CLOEXEC, minimumReadFD)
            close(fds[0])
            guard read >= 0, fcntl(fds[1], F_SETFD, FD_CLOEXEC) == 0 else {
                if read >= 0 { close(read) }
                close(fds[1])
                return nil
            }
            return (read, fds[1])
        }
        guard let ends else { throw BrowserHostError.unavailable("token handoff failed") }
        // 65 bytes into an empty pipe whose read end we hold: never blocks, never SIGPIPE.
        let written = write(Array((token + "\n").utf8), ends.read, ends.write)
        close(ends.write)
        guard written else {
            close(ends.read)
            throw BrowserHostError.unavailable("token handoff failed")
        }
        return ends.read
    }

    private static func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { return false }
            offset += written
        }
        return true
    }
}

/// The launcher's side of the host handshake (#341): the first line is `auth`, its reply is consumed here.
enum HostAuth {
    static let requestID = 1
    /// A reply line longer than this (no newline yet) is not an auth reply.
    static let maxReplyLine = 4096
    /// The code of the host's one pre-auth answer: its `PeerVerifier` refused our code signature (#1260, host
    /// `socket_server.h` `kPeerRefusedLine`).
    static let peerRefusedCode = "peerRefused"

    /// Sends `auth{token}` on the connected non-blocking `fd` and waits (≤ `deadline`) for `{"id":1,"ok":true}`; returns
    /// the bytes the host sent after that reply (e.g. `ready`). A `peerRefused` reply = `.peerRefused`; anything else, EOF
    /// or the deadline = `.unavailable("host rejected authentication")`. The caller closes `fd` when it throws. Cancellable.
    static func authenticate(
        _ fd: Int32, token: String, deadline: ContinuousClock.Instant, now: @Sendable () -> ContinuousClock.Instant = { .now }
    ) async throws -> Data {
        let rejected = BrowserHostError.unavailable("host rejected authentication")
        var request = BrowserHostRequest(op: BrowserHostOp.auth, args: ["token": token])
        request.id = requestID
        do {
            try await writeLine(try BrowserHostCodec.encode(request), to: fd, deadline: deadline, or: rejected, now: now)
        } catch let error as BrowserHostError where error == rejected {
            // The host refuses at accept (its refusal line, then closed), maybe before our write: the line is still
            // readable, so read the answer anyway (EOF or the passed deadline still end it as `rejected`).
        }
        let (reply, tail) = try await readReply(fd, after: Data(), deadline: deadline, or: rejected, now: now)
        if !reply.ok, reply.code == peerRefusedCode { throw BrowserHostError.peerRefused }
        guard reply.id == requestID, reply.ok else { throw rejected }
        return tail
    }

    /// Writes all of `line` on the non-blocking `fd` (≤ `deadline`, else `error`). Cancellable.
    static func writeLine(
        _ line: Data, to fd: Int32, deadline: ContinuousClock.Instant, or rejected: BrowserHostError,
        now: @Sendable () -> ContinuousClock.Instant = { .now }
    ) async throws {
        var offset = 0
        while offset < line.count {
            let written = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if written > 0 {
                offset += written
                continue
            }
            guard written < 0, errno == EAGAIN || errno == EINTR else { throw rejected }
            try await wait(until: deadline, or: rejected, now: now)
        }
    }

    /// Exactly one reply line from `fd` (`pending` = bytes already read), and the bytes after it. Not a reply, EOF,
    /// > `maxReplyLine` without newline or the deadline = `rejected`. Cancellable.
    static func readReply(
        _ fd: Int32, after pending: Data, deadline: ContinuousClock.Instant, or rejected: BrowserHostError,
        now: @Sendable () -> ContinuousClock.Instant = { .now }
    ) async throws -> (BrowserHostReply, Data) {
        var received = pending
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let newline = received.firstIndex(of: 0x0A) {
                guard case let .reply(reply)? = BrowserHostCodec.decode(received[..<newline]) else { throw rejected }
                return (reply, Data(received[received.index(after: newline)...]))
            }
            guard received.count <= maxReplyLine else { throw rejected }
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                received.append(contentsOf: chunk[0 ..< count])
                continue
            }
            guard count < 0, errno == EAGAIN || errno == EINTR else { throw rejected } // EOF or error
            try await wait(until: deadline, or: rejected, now: now)
        }
    }

    private static func wait(
        until deadline: ContinuousClock.Instant, or error: BrowserHostError, now: @Sendable () -> ContinuousClock.Instant
    ) async throws {
        let left = deadline - now()
        if left <= .zero { throw error }
        try await Task.sleep(for: min(.milliseconds(5), left))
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

    enum SocketState: Equatable {
        /// Nothing at the path (a stale socket of ours was removed).
        case free
        /// A host still listens there: left untouched.
        case live
    }

    /// The socket path before a spawn: absent → free; our socket nobody listens on (non-blocking `connect` →
    /// `ECONNREFUSED`) → unlinked, free; a listener → live (probe closed at once, file untouched; the host counts a
    /// connect + close with no byte as a probe, not a failed auth); anything else there (not a socket, not ours, a link,
    /// `EACCES` or other connect error) → refused.
    static func probeSocket(_ path: String) throws -> SocketState {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return .free }
            throw BrowserHostError.unavailable("cannot inspect \(path)")
        }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else {
            throw BrowserHostError.unavailable("\(path) is not our socket")
        }
        guard let fd = makeSocket() else { throw BrowserHostError.unavailable("cannot probe \(path)") }
        defer { close(fd) }
        switch connect(fd, path) {
        case 0: return .live
        case EINPROGRESS: return .live // something accepted the connection attempt
        case ENOENT: return .free // removed meanwhile
        case ECONNREFUSED:
            // Also what a live listener with a full backlog answers (measured: unaccepted probes fill it): a host holding
            // its instance lock is live whatever connect said.
            if try instanceLockHeld(path) { return .live }
            guard unlink(path) == 0 || errno == ENOENT else { throw BrowserHostError.unavailable("cannot remove \(path)") }
            return .free
        default: throw BrowserHostError.unavailable("cannot probe \(path)")
        }
    }

    /// The host's `<socket>.lock` is flock-held (a host holds it for life; the file is never unlinked). Missing = not held;
    /// a link or other open error = refused. Tested with a shared non-blocking lock, released at once.
    static func instanceLockHeld(_ socketPath: String) throws -> Bool {
        let path = socketPath + ".lock"
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return false }
            throw BrowserHostError.unavailable("cannot probe \(path)")
        }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            return false
        }
        guard errno == EWOULDBLOCK else { throw BrowserHostError.unavailable("cannot probe \(path)") }
        return true
    }

    /// A non-blocking AF_UNIX socket (CLOEXEC, no SIGPIPE, 1 MiB buffers), or nil.
    private static func makeSocket() -> Int32? {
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
        return fd
    }

    /// `connect(2)` to `path`: 0 or its errno.
    private static func connect(_ fd: Int32, _ path: String) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.prefix($0.count - 1)) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        return result == 0 ? 0 : errno
    }

    /// One non-blocking connect attempt: the connected descriptor (non-blocking, CLOEXEC, no SIGPIPE), or nil when
    /// nothing listens yet. Throws when the listener belongs to another user (the host also checks us: `LOCAL_PEERCRED`).
    static func connect(_ path: String) throws -> Int32? {
        guard let fd = makeSocket() else { return nil }
        let result = connect(fd, path)
        if result != 0 {
            guard result == EINPROGRESS, connected(fd) else {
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
    /// Times `stuckWriteLimit` (this connection's and its media connections') and `terminate`'s `killAfter`: the
    /// launcher's `now` (test seam).
    private let now: @Sendable () -> ContinuousClock.Instant

    /// Where and how a media connection reaches this host (#317). The token is the launch's (never logged).
    struct MediaAccess: Sendable {
        var socketPath: String
        var token: String
        /// The launch's `HostPeerCheck` verdict for this host: a media socket failing it never gets the token.
        var isHost: @Sendable (Int32) -> Bool
    }

    private let media: MediaAccess?
    /// The newest media connection's socket: shut down by the exit watcher above, or when a newer one replaces it. One
    /// waiter per host, not per media connection.
    private let mediaSlot = MediaSlot()
    /// `openMedia()`: connect retries, auth and the `media` reply share one deadline this long.
    static let mediaConnectTimeout: Duration = .seconds(5)

    /// `pending` = bytes already read from `fd` (after the auth reply), split before anything read later.
    /// `onReaderExit` (test seam) runs on the reader thread once it has closed the descriptor.
    init(
        fd: Int32, process: ManagedProcess, stuckWriteLimit: Duration = defaultStuckWriteLimit, logDrained: Task<Void, Never>? = nil,
        pending: Data = Data(), media: MediaAccess? = nil, now: @escaping @Sendable () -> ContinuousClock.Instant,
        onReaderExit: (@Sendable () -> Void)? = nil
    ) {
        let socket = HostSocket(fd: fd)
        self.media = media
        self.now = now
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
            socket.readLines(into: buffer, pending: pending)
            onReaderExit?()
        }
        let group = process.group
        let mediaSlot = self.mediaSlot
        Task.detached {
            _ = await group.waitForExit()
            socket.shutdown()
            mediaSlot.finish()
        }
    }

    deinit {
        socket.shutdown()
        // Nobody can take `incoming` any more: a reader blocked in `push` (unread lines past high water) must wake to exit.
        // Releasing the unfolding stream also runs its onCancel; this doesn't depend on that.
        buffer.cancel()
    }

    /// Test seams: bytes read and not yet taken from `incoming`; writers waiting behind the current one; whether a writer
    /// holds the line.
    var bufferedBytes: Int { buffer.bufferedBytes }
    var queuedWriters: Int { gate.waiterCount }
    var isWriting: Bool { gate.isHeld }
    /// Test seam: callers parked on the host's exit (the watcher; media connections add none).
    var waiterCountForTesting: Int { process.group.waiterCount }
    /// Test seam: how the host ended (nil while it runs).
    var hostTermination: Termination? { process.termination }

    /// Returns once the host's exit and stderr tail are in the log (immediately without a log). Test seam.
    func logFlushed() async {
        await logDrained?.value
    }

    func write(_ line: Data) async throws {
        try await socket.writeWhole(line, gate: gate, stuckWriteLimit: stuckWriteLimit, now: now)
    }

    func openMedia() async throws -> any BrowserHostMediaConnection {
        try await openMedia(timeout: Self.mediaConnectTimeout)
    }

    /// `openMedia()` with its deadline (test seam): connect every `UnixSocketHostLauncher.pollInterval` (peer uid
    /// checked), `auth` with the launch token, then `{"id":2,"op":"media","args":{}}` answered by exactly
    /// `{"id":2,"ok":true,"result":{"media":"ready"}}` (else `.unavailable("host refused the media channel")`); bytes
    /// after that reply are the first records. Cancellable; the socket is closed on any throw. `now` (test seam) times the
    /// deadline: a frozen one never passes, so a stalled test machine can't fail an open that is only slow (#424).
    func openMedia(
        timeout: Duration, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) async throws -> UnixSocketMediaConnection {
        guard let media else { throw BrowserHostError.unavailable("no media channel") }
        // A host that has exited may have been relaunched on this socket path: never reach that one with this token.
        let gone = BrowserHostError.unavailable("host exited")
        if process.termination != nil { throw gone }
        let deadline = now() + timeout
        var descriptor: Int32?
        while descriptor == nil {
            if process.termination != nil { throw gone }
            descriptor = try HostSocketFiles.connect(media.socketPath)
            if descriptor != nil { break }
            let left = deadline - now()
            if left <= .zero { throw BrowserHostError.unavailable("media connect timed out") }
            try await Task.sleep(for: min(UnixSocketHostLauncher.pollInterval, left))
        }
        guard let fd = descriptor else { throw BrowserHostError.unavailable("media connect timed out") }
        do {
            if process.termination != nil { throw gone }
            guard media.isHost(fd) else { throw HostPeerCheck.notTheHost }
            let afterAuth = try await HostAuth.authenticate(fd, token: media.token, deadline: deadline, now: now)
            let refused = BrowserHostError.unavailable("host refused the media channel")
            var request = BrowserHostRequest(op: BrowserHostOp.media)
            request.id = UnixSocketMediaConnection.handshakeID
            try await HostAuth.writeLine(try BrowserHostCodec.encode(request), to: fd, deadline: deadline, or: refused, now: now)
            let (reply, records) = try await HostAuth.readReply(fd, after: afterAuth, deadline: deadline, or: refused, now: now)
            guard reply.id == UnixSocketMediaConnection.handshakeID, reply.ok, reply.result?["media"] == "ready" else { throw refused }
            let connection = UnixSocketMediaConnection(fd: fd, pending: records, stuckWriteLimit: stuckWriteLimit, now: self.now)
            // Registered after the exit check: a host that exited meanwhile shuts it right here.
            mediaSlot.replace(with: connection.socket, hostGone: process.termination != nil)
            return connection
        } catch {
            close(fd)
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
        let deadline = now() + killAfter
        while process.termination == nil, now() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await process.terminate(grace: process.termination == nil ? .zero : killAfter)
    }
}

/// The current media socket of one host connection (#317).
final class MediaSlot: Sendable {
    private let state = Mutex<HostSocket?>(nil)

    /// Makes `socket` current and shuts the one it replaces (the host replaces its old media connection too).
    func replace(with socket: HostSocket, hostGone: Bool) {
        let old = state.withLock { current -> HostSocket? in
            defer { current = socket }
            return current
        }
        old?.shutdown()
        if hostGone { finish() }
    }

    /// Host exit: shuts the current one; later ones are shut on `replace`.
    func finish() {
        state.withLock { $0 }?.shutdown()
    }
}

/// The socket descriptor. Only the reader thread closes it (after `shutdown` or EOF wakes it); writers use it under the
/// lock and see -1 once closed. Shared by the control and the media connection (#317).
final class HostSocket: Sendable {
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

    /// One whole line under `gate` (FIFO): non-blocking writes with backoff (1→20 ms), cancellable; no progress for
    /// `stuckWriteLimit` (timed by `now`) → `.unavailable("write stalled")`; a failure after part of the line shuts the socket.
    func writeWhole(
        _ line: Data, gate: LineGate, stuckWriteLimit: Duration, now clockNow: @Sendable () -> ContinuousClock.Instant
    ) async throws {
        guard !line.isEmpty else { return }
        try await gate.acquire()
        defer { gate.release() }
        var offset = 0
        var pause: Duration = .milliseconds(1)
        var stalledSince: ContinuousClock.Instant?
        do {
            while offset < line.count {
                try Task.checkCancellation()
                let written = try send(line, from: offset)
                if written > 0 {
                    offset += written
                    pause = .milliseconds(1)
                    stalledSince = nil
                    continue
                }
                let now = clockNow()
                if let stalledSince, now - stalledSince >= stuckWriteLimit { throw BrowserHostError.unavailable("write stalled") }
                if stalledSince == nil { stalledSince = now }
                try await Task.sleep(for: pause)
                pause = min(pause * 2, .milliseconds(20))
            }
        } catch {
            // Half a line would corrupt every later one: the connection is over.
            if offset > 0 { shutdown() }
            throw error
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

    /// Reader thread: `consume(pending)` first, then each chunk read until `consume` returns false, EOF or an error; then
    /// closes the descriptor. Blocks in `poll` for the connection's life.
    func readLoop(pending: Data, chunkSize: Int = 256 * 1024, _ consume: (Data) -> Bool) {
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var reading = pending.isEmpty || consume(pending)
        while reading {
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
            reading = consume(Data(chunk[0 ..< count]))
        }
        state.withLock { state in
            if !state.shutDown { _ = Darwin.shutdown(state.fd, SHUT_RDWR) }
            close(state.fd)
            state.fd = -1
            state.shutDown = true
        }
    }

    /// Reader thread: `pending` first, then blocks in `poll` for the connection's life.
    func readLines(into buffer: OutputBuffer, pending: Data = Data()) {
        let maxLine = BrowserHostCodec.maxLine
        var splitter = LineSplitter(maxLineLength: maxLine)
        /// Bytes since the last newline: an endless line ends the stream without waiting for its newline.
        var open = 0
        /// False once the stream must end (oversize line).
        func consume(_ bytes: Data) -> Bool {
            for output in splitter.append(bytes) {
                guard case .line = output else { return false }
                buffer.push(output)
            }
            if let newline = bytes.lastIndex(of: 0x0A) { open = bytes.endIndex - newline - 1 } else { open += bytes.count }
            return open <= maxLine
        }
        readLoop(pending: pending, consume)
        buffer.finish()
    }
}

/// FIFO async mutex for whole-line writes; a waiter cancelled before its turn leaves with `CancellationError`.
final class LineGate: Sendable {
    private struct State {
        var held = false
        var next: UInt64 = 0
        var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, any Error>)] = []
    }

    private let state = Mutex(State())

    var waiterCount: Int { state.withLock { $0.waiters.count } }
    var isHeld: Bool { state.withLock { $0.held } }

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
