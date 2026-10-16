import Foundation

/// The user's login-shell environment, captured once, so agents get the same PATH and tools as a terminal.
/// launchd starts the daemon with an almost empty environment, and a daemon started from a terminal
/// (or from inside Claude Code) has one that shouldn't leak into agents, so neither is used.
actor ShellEnvironment {
    static let marker = "__PERCOLATOR_ENV__"

    private let shell: String
    private let timeout: Duration
    private var cached: [String: String]?
    private var inFlight: Task<[String: String], Never>?

    init(shell: String = ShellEnvironment.loginShell(), timeout: Duration = .seconds(10)) {
        self.shell = shell
        self.timeout = timeout
    }

    /// The captured environment, or `fallback()` if the shell failed or took longer than `timeout`.
    func environment() async -> [String: String] {
        if let cached { return cached }
        if let inFlight { return await inFlight.value }
        let task = Task { await self.capture() ?? Self.fallback() }
        inFlight = task
        let environment = await task.value
        cached = environment
        inFlight = nil
        return environment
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
        // Race the read against the deadline: a descendant that outlives the process group kill (a daemonizing
        // helper started by an rc file) keeps the pipe open, so the output stream alone may never end.
        let timeout = self.timeout
        let (encoded, timedOut) = await withTaskGroup(of: (String?, Bool).self) { group in
            group.addTask {
                var encoded: String?
                for await output in process.output {
                    guard case let .line(data) = output, let line = String(data: data, encoding: .utf8),
                          let range = line.range(of: Self.marker) else { continue }
                    encoded = String(line[range.upperBound...])
                }
                return (encoded, false)
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return (nil, !Task.isCancelled)
            }
            let first = await group.next() ?? (nil, false)
            group.cancelAll()
            return first
        }
        if timedOut {
            await process.terminate(grace: .seconds(1))
            return nil
        }
        let termination = await process.waitForExit()
        guard termination == .exited(0), let encoded, let data = Data(base64Encoded: encoded) else { return nil }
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
