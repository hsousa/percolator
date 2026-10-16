import Foundation

/// The user's login-shell environment, captured once, so agents get the same PATH and tools as a terminal.
/// launchd starts the daemon with an almost empty environment, and a daemon started from a terminal
/// (or from inside Claude Code) has one that shouldn't leak into agents, so neither is used.
actor ShellEnvironment {
    static let marker = "__PERCOLATOR_ENV__"

    private let shell: String
    private let timeout: Duration
    private var cached: [String: String]?

    init(shell: String = ShellEnvironment.loginShell(), timeout: Duration = .seconds(10)) {
        self.shell = shell
        self.timeout = timeout
    }

    /// The captured environment, or `fallback()` if the shell failed or took longer than `timeout`.
    func environment() async -> [String: String] {
        if let cached { return cached }
        let environment = await capture() ?? Self.fallback()
        cached = environment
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
        let timeout = self.timeout
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            await process.terminate(grace: .seconds(1))
        }
        var encoded: String?
        for await output in process.output {
            guard case let .line(data) = output, let line = String(data: data, encoding: .utf8),
                  let range = line.range(of: Self.marker) else { continue }
            encoded = String(line[range.upperBound...])
        }
        let termination = await process.waitForExit()
        watchdog.cancel()
        guard termination == .exited(0), let encoded, let data = Data(base64Encoded: encoded) else { return nil }
        return Self.parse(data)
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
