// Connection to the CEF host: newline-delimited JSON over a Unix socket.
// Connects with retry (every 0.5 s), never blocks the main thread on writes
// (what the host can't take yet is queued and flushed when writable), and
// spawns the host when nothing is listening unless PCEF_HOST=0.
import AppKit
import Darwin

@MainActor
final class HostConnection {
    var onConnected: (() -> Void)?
    var onLost: (() -> Void)?
    var onMessage: (([String: Any]) -> Void)?

    /// When the last `geom` went out (CACurrentMediaTime), for resize timing.
    private(set) var lastGeomSentAt: CFTimeInterval = 0
    private(set) var spawnedHost = false
    var isConnected: Bool { fd >= 0 }

    let socketPath: String
    private let outDir: URL
    private let mayspawn: Bool
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var inbuf = Data()
    private var outbuf = Data()
    private var retrying = false
    private var failures = 0

    init(outDir: URL) {
        self.outDir = outDir
        let env = ProcessInfo.processInfo.environment
        if let s = env["PCEF_SOCKET"], !s.isEmpty {
            socketPath = s
        } else {
            socketPath = NSHomeDirectory() + "/Library/Caches/percolator-spike/run/pcef.sock"
        }
        mayspawn = env["PCEF_HOST"] != "0"
    }

    func start() {
        Log.line("socket \(socketPath) spawn=\(mayspawn ? "auto" : "off (PCEF_HOST=0)")")
        connect()
    }

    // MARK: Connect / retry

    private func connect() {
        guard fd < 0 else { return }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = socketPath
        guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Log.line("socket path too long (\(path.utf8.count) bytes): \(path)")
            close(s)
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            _ = path.withCString { strlcpy(buf.baseAddress!.assumingMemoryBound(to: CChar.self), $0, buf.count) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0 else {
            close(s)
            failures += 1
            // Nothing listening: start the host on the first failure, and
            // again if it never came up (every 10 s of failed retries).
            if mayspawn, failures == 1 || failures % 20 == 0 { spawnHost() }
            retry()
            return
        }
        failures = 0
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)
        fd = s
        fdRef = FdRef(s)
        inbuf = Data()
        outbuf = Data()
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: .main)
        src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readable() } }
        attach(src)
        src.resume()
        readSource = src
        Log.line("connected")
        onConnected?()
    }

    private func retry() {
        guard !retrying else { return }
        retrying = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                self?.retrying = false
                self?.connect()
            }
        }
    }

    /// The socket is closed only once every dispatch source on it has been
    /// cancelled (closing it under a live source is undefined): each source
    /// holds a reference, released in its cancel handler; the last one closes.
    private final class FdRef {
        let fd: Int32
        private var refs = 0
        init(_ fd: Int32) { self.fd = fd }
        func retain() { refs += 1 }
        func release() {
            refs -= 1
            if refs == 0 { close(fd) }
        }
    }

    private var fdRef: FdRef?

    private func attach(_ src: DispatchSourceProtocol) {
        guard let r = fdRef else { return }
        r.retain()
        src.setCancelHandler { r.release() }
    }

    private func disconnect() {
        let r = fdRef
        fdRef = nil
        readSource?.cancel()
        writeSource?.cancel()
        readSource = nil
        writeSource = nil
        if r == nil, fd >= 0 { close(fd) }  // no source ever attached
        fd = -1
        Log.line("host lost")
        onLost?()
        retry()
    }

    // MARK: Spawn

    private var hostApp: NSRunningApplication?
    private var launching = false

    /// Whether the host this viewer started is still running (or launching).
    private func spawnedHostAlive() -> Bool {
        if launching { return true }
        guard let app = hostApp else { return false }
        if !app.isTerminated { return true }
        Log.line("spawned host pid=\(app.processIdentifier) gone")
        hostApp = nil
        return false
    }

    /// Starts the host through LaunchServices, not as a child process. A
    /// posix_spawn child joins the viewer's coalition, and macOS treats it as
    /// part of CEFViewer.app: once the viewer quits with the host running on,
    /// the Dock marks the viewer as "running in background" and ~30 s later
    /// background task management posts "CEFViewer.app is running in the
    /// background"; the host's network use is also attributed to the viewer
    /// (local network prompt). LaunchServices gives the host its own
    /// coalition and makes it responsible for itself. It still records the
    /// viewer as its parent app, hence stopSpawnedHost. Not activated (it is
    /// background only anyway). Logs to out/host.log (PCEF_LOG). A
    /// still-starting host (CEF can take seconds before it listens) is never
    /// clobbered by a second launch.
    private func spawnHost() {
        if spawnedHostAlive() {
            Log.line("spawn: host pid=\(hostApp?.processIdentifier ?? 0) still starting, not respawning")
            return
        }
        let app = outDir.appendingPathComponent("PercolatorCEFHost.app")
        guard FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/PercolatorCEFHost").path) else {
            Log.line("spawn: no host at \(app.path) (run scripts/build.sh)")
            return
        }
        var env = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("PCEF_") }
        if env["PCEF_URL"]?.isEmpty ?? true {
            env["PCEF_URL"] = outDir.deletingLastPathComponent().appendingPathComponent("testpage/index.html").absoluteString
        }
        let log = outDir.appendingPathComponent("host.log").path
        env["PCEF_LOG"] = log
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.addsToRecentItems = false
        cfg.promptsUserIfNeeded = false
        cfg.environment = env
        launching = true
        spawnedHost = true
        let url = env["PCEF_URL"] ?? ""
        NSWorkspace.shared.openApplication(at: app, configuration: cfg) { [weak self] running, error in
            let pid = running?.processIdentifier ?? 0
            let err = error.map { "\($0)" } ?? "none"
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.launching = false
                    self.hostApp = running
                    Log.line("spawned host pid=\(pid) error=\(err) log=\(log) url=\(url)")
                }
            }
        }
    }

    /// A host this viewer launched is still recorded as the viewer's child
    /// (LaunchServices parentASN): left running after the viewer quits, it
    /// marks CEFViewer as running in the background and macOS posts "App
    /// Running in Background" ~30 s later. So it stops with the viewer
    /// (SIGTERM: the host closes its browsers and exits). A host started
    /// from a shell (run.sh) is not ours and keeps running.
    func stopSpawnedHost() {
        guard let app = hostApp, !app.isTerminated else { return }
        Log.line("stopping the host this viewer launched (pid \(app.processIdentifier))")
        kill(app.processIdentifier, SIGTERM)
    }

    // MARK: Read / write

    private func readable() {
        var buf = [UInt8](repeating: 0, count: 65536)
        let n = read(fd, &buf, buf.count)
        if n < 0, errno == EAGAIN || errno == EINTR { return }
        guard n > 0 else { disconnect(); return }
        inbuf.append(buf, count: n)
        while let nl = inbuf.firstIndex(of: 0x0A) {
            let line = inbuf[inbuf.startIndex..<nl]
            inbuf = Data(inbuf[(nl + 1)...])
            if let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { onMessage?(m) }
            if fd < 0 { return }
        }
    }

    func send(_ m: [String: Any]) {
        guard fd >= 0, var d = try? JSONSerialization.data(withJSONObject: m) else { return }
        if m["t"] as? String == "geom" { lastGeomSentAt = CACurrentMediaTime() }
        d.append(0x0A)
        outbuf.append(d)
        flush()
    }

    private func flush() {
        while fd >= 0, !outbuf.isEmpty {
            let n = outbuf.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            if n < 0, errno == EAGAIN { break }
            guard n > 0 else { disconnect(); return }
            outbuf.removeFirst(n)
        }
        guard fd >= 0 else { return }
        if !outbuf.isEmpty, writeSource == nil {
            let src = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
            src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
            attach(src)
            src.resume()
            writeSource = src
        } else if outbuf.isEmpty, let src = writeSource {
            src.cancel()
            writeSource = nil
        }
    }
}
