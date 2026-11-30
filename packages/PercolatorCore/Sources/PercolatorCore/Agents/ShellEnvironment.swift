import Foundation
import os

/// An environment known without waiting on a login shell (`ShellEnvironment.known()`): `isCurrent` false means a capture
/// is due (none yet, a stale one, or one in flight). `failure` is set while `environment` is the fallback a failed
/// capture left (the supervisor then retries, #455).
struct KnownEnvironment: Sendable {
    var environment: [String: String]
    var isCurrent: Bool
    var failure: ShellEnvironment.CaptureFailure?

    init(environment: [String: String], isCurrent: Bool, failure: ShellEnvironment.CaptureFailure? = nil) {
        self.environment = environment
        self.isCurrent = isCurrent
        self.failure = failure
    }
}

/// The user's login-shell environment, so agents get the same PATH and tools as a terminal. It is captured on first use
/// and kept until a shell startup file changes (or `maxAge` passes; a fallback only lasts `retryAfter`), so a profile edit reaches terminals and agents
/// started afterwards without restarting the daemon. Files a startup file merely sources aren't watched; `maxAge` bounds that.
/// launchd starts the daemon with an almost empty environment, and a daemon started from a terminal
/// (or from inside Claude Code) has one that shouldn't leak into agents, so neither is used.
actor ShellEnvironment {
    /// Its executor (#761): every freshness check stats the startup files, `known()` included (synchronous), so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.shell-environment"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let marker = "__PERCOLATOR_ENV__"
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "environment")

    /// Why a capture produced no environment (logged with its duration; `KnownEnvironment.failure`).
    enum CaptureFailure: Error, Equatable, Sendable, CustomStringConvertible {
        /// The shell couldn't be spawned.
        case launch(String)
        /// The shell ended other than with status 0.
        case exited(Termination)
        /// No marked line before `timeout`.
        case timedOut
        /// The shell exited 0 without printing the marked line.
        case noMarker
        /// The marked line wasn't base64.
        case undecodable
        /// The capturing task was cancelled (shutdown); not logged as a failure.
        case cancelled

        var description: String {
            switch self {
            case let .launch(reason): "couldn't launch: \(reason)"
            case let .exited(.exited(status)): "exited with status \(status)"
            case let .exited(.signaled(signal)): "killed by signal \(signal)"
            case .timedOut: "timed out"
            case .noMarker: "printed no environment"
            case .undecodable: "printed an undecodable environment"
            case .cancelled: "cancelled"
            }
        }
    }

    /// The files whose change invalidates a capture: the usual startup files of zsh, bash and fish.
    static func defaultStartupFiles(home: String = NSHomeDirectory()) -> [URL] {
        let home = URL(fileURLWithPath: home, isDirectory: true)
        let names = [".zshenv", ".zprofile", ".zshrc", ".zlogin", ".bash_profile", ".bash_login", ".profile", ".bashrc", ".config/fish/config.fish"]
        return names.map { home.appending(path: $0) }
    }

    private struct Capture {
        let environment: [String: String]
        let fingerprint: [String: Date?]
        let at: ContinuousClock.Instant
        let failure: CaptureFailure?
        /// A failed capture's: the last successful capture's environment (what it serves), nil when none succeeded yet.
        var lastGood: [String: String]?
        var failed: Bool { failure != nil }
    }

    private let shell: String
    private let timeout: Duration
    private let startupFiles: [URL]
    private let maxAge: Duration
    private let retryAfter: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    /// Times `timeout` (tests drive it).
    private let clock: any Clock<Duration>
    private var cached: Capture?
    private var inFlight: Task<Capture, Never>?
    /// Set by `invalidate()`: the cached capture is never current until the next capture lands.
    private var invalidated = false

    init(
        shell: String = ShellEnvironment.loginShell(), timeout: Duration = .seconds(10),
        startupFiles: [URL] = ShellEnvironment.defaultStartupFiles(), maxAge: Duration = .seconds(3600),
        retryAfter: Duration = .seconds(30), now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.shell = shell
        self.clock = clock
        self.timeout = timeout
        self.startupFiles = startupFiles
        self.maxAge = maxAge
        self.retryAfter = retryAfter
        self.now = now
    }

    /// Modification time of each startup file (nil: absent), so an edit, a new file or a deletion all change it.
    private func fingerprint() -> [String: Date?] {
        var result: [String: Date?] = [:]
        for file in startupFiles {
            let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            result[file.path] = .some(modified)
        }
        return result
    }

    private func isCurrent(_ capture: Capture) -> Bool {
        !invalidated && now() - capture.at < (capture.failed ? retryAfter : maxAge) && capture.fingerprint == fingerprint()
    }

    /// What is known without running the shell: the last capture (current while `environment()` would return it as is),
    /// else `fallback()`, never current. A caller that can't wait (a hello, startup) uses this and, when it isn't current,
    /// captures in the background.
    func known() -> KnownEnvironment {
        guard let cached else { return KnownEnvironment(environment: Self.fallback(), isCurrent: false) }
        return KnownEnvironment(
            environment: cached.environment, isCurrent: inFlight == nil && isCurrent(cached), failure: cached.failure)
    }

    /// The captured environment. When the shell fails or takes longer than `timeout`: the last successful capture if there
    /// was one (#1116: a transient failure, such as a hung directory service, must not hide the person's tools), else
    /// `fallback()`. Captured again when a startup file changed since, or the capture is older than `maxAge`
    /// (a failed capture is only kept for `retryAfter`, so a transient failure heals).
    func environment() async -> [String: String] {
        if let cached, isCurrent(cached) { return cached.environment }
        if let inFlight { return await inFlight.value.environment }
        // The fingerprint is taken before the capture: an edit that lands while the shell runs triggers another capture.
        let before = fingerprint()
        let now = self.now
        let lastGood = cached.flatMap { $0.failed ? $0.lastGood : $0.environment }
        let task = Task {
            switch await self.captureResult() {
            case let .success(captured): Capture(environment: captured, fingerprint: before, at: now(), failure: nil)
            case let .failure(failure):
                Capture(environment: lastGood ?? Self.fallback(), fingerprint: before, at: now(), failure: failure, lastGood: lastGood)
            }
        }
        inFlight = task
        let result = await task.value
        cached = result
        inFlight = nil
        invalidated = false
        return result.environment
    }

    /// Forgets the last capture, so the next `environment()` captures again (`providers.check`, #457). A capture in
    /// flight is kept: the next `environment()` joins it, so two never run at once.
    /// `known()` keeps answering the last capture (not current) meanwhile.
    func invalidate() {
        invalidated = true
    }

    /// `captureResult()`'s environment, nil on any failure.
    func capture() async -> [String: String]? {
        try? await captureResult().get()
    }

    /// Runs `<shell> -l -i -c` from a minimal environment and reads back `env -0`, base64-encoded on one
    /// marked line so startup-file noise and multi-line values can't corrupt it. A failure is logged with its kind and
    /// how long the shell ran (a cancellation isn't).
    func captureResult() async -> Result<[String: String], CaptureFailure> {
        let started = ContinuousClock.now
        let result = await runCapture()
        let elapsed = ContinuousClock.now - started
        switch result {
        case .success:
            Self.logger.info("Captured the login-shell environment of \(self.shell, privacy: .public) in \(elapsed, privacy: .public)")
        case .failure(.cancelled):
            break
        case let .failure(failure):
            Self.logger.error(
                "Login-shell capture of \(self.shell, privacy: .public) failed after \(elapsed, privacy: .public): \(failure.description, privacy: .public)")
        }
        return result
    }

    private enum Read: Sendable {
        case encoded(String)
        case failed(CaptureFailure)
    }

    private func runCapture() async -> Result<[String: String], CaptureFailure> {
        let home = NSHomeDirectory()
        let seed = [
            "HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "SHELL": shell,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "dumb", "TMPDIR": NSTemporaryDirectory(),
        ]
        let command = "printf '\\n%s' \(Self.marker); /usr/bin/env -0 | /usr/bin/base64"
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(ProcessConfiguration(
                executable: URL(fileURLWithPath: shell),
                arguments: ["-l", "-i", "-c", command],
                environment: seed,
                currentDirectory: URL(fileURLWithPath: home, isDirectory: true)
            ))
        } catch {
            return .failure(.launch(String(describing: error)))
        }
        process.closeInput()
        // Race the whole capture against the deadline: a descendant that outlives the process group kill (a daemonizing
        // helper started by an rc file) keeps the pipe open, so the output stream alone may never end. The reader stops at
        // the marker line, so such a descendant can't discard a capture the shell already printed.
        let timeout = self.timeout, clock = self.clock
        let read = await withTaskGroup(of: Read.self) { group in
            group.addTask {
                var encoded: String?
                for await output in process.output {
                    guard case let .line(data) = output, let line = String(data: data, encoding: .utf8),
                          let range = line.range(of: Self.marker) else { continue }
                    encoded = String(line[range.upperBound...])
                    break
                }
                // Cancelled (the timeout won): the output loop ended without the shell exiting, and `waitForExit` isn't
                // cancellable, so waiting here would hold the group until the shell ends on its own.
                if Task.isCancelled { return .failed(.cancelled) }
                let termination = await process.waitForExit()
                guard termination == .exited(0) else { return .failed(.exited(termination)) }
                guard let encoded else { return .failed(.noMarker) }
                return .encoded(encoded)
            }
            group.addTask {
                do {
                    try await clock.sleep(for: timeout)
                    return .failed(.timedOut)
                } catch {
                    return .failed(.cancelled)
                }
            }
            let first = await group.next() ?? .failed(.cancelled)
            group.cancelAll()
            return first
        }
        // Always reap the group (it also holds any leftover descendant), even when this task was cancelled: an
        // unstructured task isn't cancelled with us, so the SIGKILL escalation still runs.
        _ = await Task { await process.terminate(grace: .seconds(1)) }.value
        let encoded: String
        switch read {
        case let .failed(failure): return .failure(failure)
        case let .encoded(value): encoded = value
        }
        guard let data = Data(base64Encoded: encoded) else { return .failure(.undecodable) }
        var environment = Self.parse(data)
        for junk in ["PWD", "OLDPWD", "SHLVL", "_"] { environment[junk] = nil }
        if environment["TERM"] == nil || environment["TERM"] == seed["TERM"] { environment["TERM"] = "xterm-256color" }
        return .success(environment)
    }

    /// Parses `env -0` output: NUL-separated `KEY=value` entries.
    static func parse(_ data: Data) -> [String: String] {
        var environment: [String: String] = [:]
        for entry in data.split(separator: 0) {
            let text = String(decoding: entry, as: UTF8.self)
            guard let equals = text.firstIndex(of: "="), equals != text.startIndex else { continue }
            environment[String(text[..<equals])] = String(text[text.index(after: equals)...])
        }
        return environment
    }

    /// Version managers' shim directories (mise, asdf, volta), relative to the home directory: an agent CLI installed
    /// with a managed Node lives behind one of them, outside every system directory (#1116).
    static let versionManagerShims = [".local/share/mise/shims", ".asdf/shims", ".volta/bin"]

    /// Enough to find the agent CLIs in their usual install locations when no capture of the shell ever succeeded: the
    /// native installer's `~/.local/bin`, the version managers' shims that exist, Homebrew, the system.
    static func fallback(home: String = NSHomeDirectory()) -> [String: String] {
        let shims = versionManagerShims.map { "\(home)/\($0)" }.filter { FileManager.default.fileExists(atPath: $0) }
        let path = ["\(home)/.local/bin"] + shims + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        return [
            "HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "SHELL": loginShell(),
            "TMPDIR": NSTemporaryDirectory(), "PATH": path.joined(separator: ":"),
        ]
    }

    static func loginShell() -> String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if !path.isEmpty { return path }
        }
        return "/bin/zsh"
    }
}
