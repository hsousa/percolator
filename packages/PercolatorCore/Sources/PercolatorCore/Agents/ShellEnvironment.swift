import Foundation

/// An environment known without waiting on a login shell (`ShellEnvironment.known()`): `isCurrent` false means a capture
/// is due (none yet, a stale one, or one in flight).
struct KnownEnvironment: Sendable {
    var environment: [String: String]
    var isCurrent: Bool
}

/// The user's login-shell environment, so agents get the same PATH and tools as a terminal. It is captured on first use
/// and kept until a shell startup file changes (or `maxAge` passes; a fallback only lasts `retryAfter`), so a profile edit reaches terminals and agents
/// started afterwards without restarting the daemon. Files a startup file merely sources aren't watched; `maxAge` bounds that.
/// launchd starts the daemon with an almost empty environment, and a daemon started from a terminal
/// (or from inside Claude Code) has one that shouldn't leak into agents, so neither is used.
actor ShellEnvironment {
    static let marker = "__PERCOLATOR_ENV__"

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
        let failed: Bool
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
        now() - capture.at < (capture.failed ? retryAfter : maxAge) && capture.fingerprint == fingerprint()
    }

    /// What is known without running the shell: the last capture (current while `environment()` would return it as is),
    /// else `fallback()`, never current. A caller that can't wait (a hello, startup) uses this and, when it isn't current,
    /// captures in the background.
    func known() -> KnownEnvironment {
        guard let cached else { return KnownEnvironment(environment: Self.fallback(), isCurrent: false) }
        return KnownEnvironment(environment: cached.environment, isCurrent: inFlight == nil && isCurrent(cached))
    }

    /// The captured environment, or `fallback()` if the shell failed or took longer than `timeout`. Captured again when a
    /// startup file changed since, or the capture is older than `maxAge`
    /// (a failed capture's fallback is only kept for `retryAfter`, so a transient failure heals).
    func environment() async -> [String: String] {
        if let cached, isCurrent(cached) { return cached.environment }
        if let inFlight { return await inFlight.value.environment }
        // The fingerprint is taken before the capture: an edit that lands while the shell runs triggers another capture.
        let before = fingerprint()
        let now = self.now
        let task = Task {
            let captured = await self.capture()
            return Capture(environment: captured ?? Self.fallback(), fingerprint: before, at: now(), failed: captured == nil)
        }
        inFlight = task
        let result = await task.value
        cached = result
        inFlight = nil
        return result.environment
    }

    /// Runs `<shell> -l -i -c` from a minimal environment and reads back `env -0`, base64-encoded on one
    /// marked line so startup-file noise and multi-line values can't corrupt it.
    func capture() async -> [String: String]? {
        let home = NSHomeDirectory()
        let seed = [
            "HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "SHELL": shell,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "dumb", "TMPDIR": NSTemporaryDirectory(),
        ]
        let command = "printf '\\n%s' \(Self.marker); /usr/bin/env -0 | /usr/bin/base64"
        guard let process = try? ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: shell),
            arguments: ["-l", "-i", "-c", command],
            environment: seed,
            currentDirectory: URL(fileURLWithPath: home, isDirectory: true)
        )) else { return nil }
        process.closeInput()
        // Race the whole capture against the deadline: a descendant that outlives the process group kill (a daemonizing
        // helper started by an rc file) keeps the pipe open, so the output stream alone may never end. The reader stops at
        // the marker line, so such a descendant can't discard a capture the shell already printed.
        let timeout = self.timeout, clock = self.clock
        let captured = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var encoded: String?
                for await output in process.output {
                    guard case let .line(data) = output, let line = String(data: data, encoding: .utf8),
                          let range = line.range(of: Self.marker) else { continue }
                    encoded = String(line[range.upperBound...])
                    break
                }
                guard let encoded, await process.waitForExit() == .exited(0) else { return nil }
                return encoded
            }
            group.addTask {
                try? await clock.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        // Always reap the group (it also holds any leftover descendant), even when this task was cancelled: an
        // unstructured task isn't cancelled with us, so the SIGKILL escalation still runs.
        _ = await Task { await process.terminate(grace: .seconds(1)) }.value
        guard let encoded = captured, let data = Data(base64Encoded: encoded) else { return nil }
        var environment = Self.parse(data)
        for junk in ["PWD", "OLDPWD", "SHLVL", "_"] { environment[junk] = nil }
        if environment["TERM"] == nil || environment["TERM"] == seed["TERM"] { environment["TERM"] = "xterm-256color" }
        return environment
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

    /// Enough to find Claude in its usual install locations when the shell can't be read.
    static func fallback() -> [String: String] {
        let home = NSHomeDirectory()
        return [
            "HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "SHELL": loginShell(),
            "TMPDIR": NSTemporaryDirectory(),
            "PATH": "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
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
