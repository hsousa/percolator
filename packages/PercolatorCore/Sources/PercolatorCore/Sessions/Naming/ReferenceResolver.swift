import Foundation
import os

/// Turns a matched reference's id into the issue's title with the configured command.
protocol ReferenceResolving: Sendable {
    /// `argv` is the reference's `resolve` (already trust-filtered by `ProjectConfigs`), run in `directory`. Nil for
    /// anything but a clean, non-empty answer.
    func resolve(_ argv: [String], id: String, in directory: URL) async -> String?
}

/// Runs `sessions.autoName.references[].resolve` through `ProcessRunner`: an explicit argv (no shell), `{id}` substituted
/// in every argument after the command, the shell environment, the session's workspace as working directory, a 5 s
/// deadline. The answer is the first non-blank line of at most 4 KiB of stdout, trimmed and without control characters;
/// a non-zero exit, a timeout, no output or a command that can't be found is nil (the namer falls back to the prompt).
///
/// The id comes from a repo-controlled pattern matched against the person's prompt, so it is checked before anything
/// runs: letters, digits, `.`, `_`, `-`, starting with a letter or digit, so it can never be read as an option.
struct ReferenceResolver: ReferenceResolving {
    static let defaultTimeout: Duration = .seconds(5)
    static let maxOutputBytes = 4096
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "naming")

    let runner: any CommandRunning
    /// The shell environment (the daemon's `base`): `PATH` finds a bare command, `HOME` its config and logins.
    let environment: @Sendable () async -> [String: String]
    let timeout: Duration

    init(runner: any CommandRunning = ProcessRunner(), environment: @escaping @Sendable () async -> [String: String], timeout: Duration = defaultTimeout) {
        self.runner = runner
        self.environment = environment
        self.timeout = timeout
    }

    func resolve(_ argv: [String], id: String, in directory: URL) async -> String? {
        guard Self.isSafeID(id), let command = argv.first, !command.isEmpty else { return nil }
        let environment = await environment()
        guard let executable = Self.executable(command, environment: environment) else {
            Self.logger.info("resolver \(command, privacy: .public) not found")
            return nil
        }
        let arguments = argv.dropFirst().map { $0.replacingOccurrences(of: "{id}", with: id) }
        let result: CommandResult
        do {
            result = try await runner.run(executable, arguments: arguments, currentDirectory: directory, environment: environment, timeout: timeout)
        } catch {
            Self.logger.info("resolver \(command, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        guard result.status == 0 else {
            Self.logger.info("resolver \(command, privacy: .public) exited \(result.status)")
            return nil
        }
        return Self.firstLine(of: result.stdout)
    }

    /// The first non-blank line of the first `maxOutputBytes` bytes, trimmed, control characters dropped.
    static func firstLine(of output: String) -> String? {
        let capped = String(decoding: Data(output.utf8.prefix(maxOutputBytes)), as: UTF8.self)
        for line in capped.split(whereSeparator: \.isNewline) {
            let clean = String(String.UnicodeScalarView(line.unicodeScalars.filter { !$0.properties.generalCategory.isControl }))
                .trimmingCharacters(in: .whitespaces)
            if !clean.isEmpty { return clean }
        }
        return nil
    }

    static func isSafeID(_ id: String) -> Bool {
        guard let first = id.unicodeScalars.first, id.count <= ReferenceMatcher.maxIDLength, isAlphanumeric(first) else { return false }
        return id.unicodeScalars.allSatisfy { isAlphanumeric($0) || $0 == "." || $0 == "_" || $0 == "-" }
    }

    private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30 ... 0x39, 0x41 ... 0x5A, 0x61 ... 0x7A: true
        default: false
        }
    }

    /// An absolute path (`~` expanded) when `command` has a slash (a relative one would depend on the daemon's working
    /// directory: nil), else the first executable `command` on `environment`'s `PATH`.
    static func executable(_ command: String, environment: [String: String]) -> URL? {
        let fileManager = FileManager.default
        if command.contains("/") {
            let path = (command as NSString).expandingTildeInPath
            return path.hasPrefix("/") && fileManager.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        for directory in (environment["PATH"] ?? "").split(separator: ":") where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true).appending(path: command)
            if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

private extension Unicode.GeneralCategory {
    var isControl: Bool { self == .control || self == .format }
}
