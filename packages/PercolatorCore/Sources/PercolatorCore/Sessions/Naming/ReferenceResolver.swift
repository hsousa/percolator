import Foundation
import os

/// Turns a matched reference's id into the issue's title with the configured command.
protocol ReferenceResolving: Sendable {
    /// `argv` is the reference's `resolve` (already trust-filtered by `ProjectConfigs`), run in `directory`. Nil for
    /// anything but a clean, non-empty answer.
    func resolve(_ argv: [String], id: String, in directory: URL) async -> String?
    /// The built-in `#N` reference (#612): the GitHub issue's title, body and kind through `gh`. Nil for anything but a clean
    /// answer (no `gh`, a remote that isn't GitHub's, a missing issue, a timeout).
    func resolveIssue(_ number: String, in directory: URL) async -> ResolvedIssue?
}

/// A GitHub issue as `gh issue view` gives it: a one-line title and a capped body (untrusted text: reference data), and
/// what its type or labels say it is.
struct ResolvedIssue: Equatable, Sendable {
    /// What an issue asks for. Only this reaches the naming prompt, never a type's or label's own text.
    enum Kind: Equatable, Sendable {
        case bug, feature, task

        /// The issue type decides; without one GitHub's (or the repository's) labels do: `enhancement`, `type: bug`,
        /// `kind/feature`. Nil when neither says, or the labels disagree.
        init?(type: String?, labels: [String]) {
            if let type, let kind = Self.named(type) {
                self = kind
                return
            }
            let kinds = labels.compactMap(Self.labelled)
            guard let first = kinds.first, kinds.allSatisfy({ $0 == first }) else { return nil }
            self = first
        }

        private static func named(_ name: String) -> Kind? {
            switch name.trimmingCharacters(in: .whitespaces).lowercased() {
            case "bug", "defect", "regression": .bug
            case "feature", "enhancement", "feature request", "feature-request": .feature
            case "task", "chore", "refactor", "documentation", "docs": .task
            default: nil
            }
        }

        /// A whole label, or what follows a `type` or `kind` prefix (`area:docs` says where, not what).
        private static func labelled(_ label: String) -> Kind? {
            guard let separator = label.firstIndex(where: { $0 == ":" || $0 == "/" }) else { return named(label) }
            let prefix = label[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            guard prefix == "type" || prefix == "kind" else { return nil }
            return named(String(label[label.index(after: separator)...]))
        }
    }

    var title: String
    var body: String
    var kind: Kind?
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

    static let maxIssueBodyLength = 1200
    static let maxIssueTitleLength = 256
    /// A bigger answer is refused, not cut (cut JSON doesn't decode).
    static let maxIssueOutputBytes = 1 << 20

    private struct IssueJSON: Decodable {
        struct Named: Decodable {
            var name: String?
        }

        var title: String?
        var body: String?
        var issueType: Named?
        var labels: [Named]?
    }

    /// One request, whatever the fields. A `gh` too old to know `issueType` refuses it before any request, a GitHub
    /// Enterprise Server without it in its answer; both name the field.
    static let issueFields = "title,body,labels,issueType"
    static let issueFieldsWithoutType = "title,body,labels"

    /// `gh issue view <number> --json <issueFields>` in `directory` (gh finds the repository from its remotes and refuses one
    /// that isn't GitHub's), with the shell environment and `timeout`. `number` must be a plain issue number.
    func resolveIssue(_ number: String, in directory: URL) async -> ResolvedIssue? {
        guard Self.isIssueNumber(number) else { return nil }
        let environment = await environment()
        guard let gh = Self.executable("gh", environment: environment) else {
            Self.logger.info("gh not found; #\(number, privacy: .public) stays unresolved")
            return nil
        }
        var result: CommandResult
        do {
            result = try await viewIssue(number, fields: Self.issueFields, gh: gh, in: directory, environment: environment)
            if result.status != 0, result.stderr.contains("issueType") {
                result = try await viewIssue(number, fields: Self.issueFieldsWithoutType, gh: gh, in: directory, environment: environment)
            }
        } catch {
            Self.logger.info("gh issue view \(number, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        guard result.status == 0 else {
            Self.logger.info("gh issue view \(number, privacy: .public) exited \(result.status)")
            return nil
        }
        return Self.issue(fromJSON: result.stdout)
    }

    private func viewIssue(
        _ number: String, fields: String, gh: URL, in directory: URL, environment: [String: String]
    ) async throws -> CommandResult {
        try await runner.run(
            gh, arguments: ["issue", "view", number, "--json", fields], currentDirectory: directory, environment: environment, timeout: timeout
        )
    }

    /// The decoded answer: the title's first line (control characters dropped, capped), the body with control characters
    /// other than line breaks dropped, trimmed and capped to `maxIssueBodyLength` characters. Nil without a title.
    static func issue(fromJSON output: String) -> ResolvedIssue? {
        guard output.utf8.count <= maxIssueOutputBytes,
              let decoded = try? JSONDecoder().decode(IssueJSON.self, from: Data(output.utf8)),
              let title = decoded.title.flatMap(firstLine(of:)) else { return nil }
        let body = String(String.UnicodeScalarView((decoded.body ?? "").unicodeScalars.filter {
            $0 == "\n" || !$0.properties.generalCategory.isControl
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = ResolvedIssue.Kind(type: decoded.issueType?.name, labels: (decoded.labels ?? []).compactMap(\.name))
        return ResolvedIssue(title: String(title.prefix(maxIssueTitleLength)), body: String(body.prefix(maxIssueBodyLength)), kind: kind)
    }

    /// 1 to 9 digits, no leading zero: what the built-in reference matches, never an option.
    static func isIssueNumber(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, first != "0", text.unicodeScalars.count <= 9 else { return false }
        return text.unicodeScalars.allSatisfy { ("0" ... "9").contains($0) }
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
