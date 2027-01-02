import Foundation
import os
import PercolatorProtocol

private let logger = Logger(subsystem: "dev.percolator.daemon", category: "create")

/// Makes new projects (#368): THE way one is created on the host, for `project.create` and any later caller. With git the
/// folder is a repository with an empty first commit, which worktrees need. One that fails or is refused leaves nothing.
actor ProjectCreator {
    struct Options: Sendable {
        var git = Git(timeout: .seconds(30))
        /// The host's home (a temp folder in tests).
        var home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        /// Replaces the host's global git config (`CloneTestConfig`).
        var globalConfig: URL?
    }

    private let options: Options
    private let environment: @Sendable () async -> [String: String]
    /// Why a project can't be made in a folder that is free on disk; nil = it can.
    private let refusal: @Sendable (URL) async -> String?
    private let addProject: @Sendable (_ path: String, _ name: String, _ space: SpaceID?) async throws -> Project
    private let turns: ProjectTurns
    /// git at work in the folder being made.
    private var preparing: Task<Void, any Error>?
    private var isStopped = false

    init(
        options: Options = Options(), turns: ProjectTurns = ProjectTurns(), environment: @escaping @Sendable () async -> [String: String],
        refusal: @escaping @Sendable (URL) async -> String?,
        addProject: @escaping @Sendable (_ path: String, _ name: String, _ space: SpaceID?) async throws -> Project
    ) {
        self.options = options
        self.turns = turns
        self.environment = environment
        self.refusal = refusal
        self.addProject = addProject
    }

    /// Makes `name`'s folder in `parent` and adds it under that name, trimmed. Goes on when the caller is cancelled.
    /// Throws `gitIdentityMissing` when git has no name and email for the commit, `gitFailed` with git's words, and
    /// `invalidRequest` with the reason for a name or place that can't be used.
    func create(name: String, parent: String, git: Bool = true, space: SpaceID? = nil) async throws -> Project {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await turns.take { try await self.make(name, in: parent, git: git, space: space) }
    }

    /// The daemon stops: nothing new is made, git ends and its folder goes; a project being added is.
    func stop() async {
        isStopped = true
        preparing?.cancel()
        await turns.ended()
    }

    private static let stopped = ProtocolError(code: .internalError, message: "Percolator is stopping")

    private func make(_ name: String, in parent: String, git: Bool, space: SpaceID?) async throws -> Project {
        guard !isStopped else { throw Self.stopped }
        let folder = try await ClaimedFolder.claim(parent: parent, name: name, home: options.home)
        let url = folder.claim.url
        // Not in the `do`: the folder may hold what someone else is putting there.
        if let reason = await refusal(url) {
            await BlockingIO.runToCompletion { folder.claim.release() }
            throw ProtocolError(code: .invalidRequest, message: reason)
        }
        do {
            guard !isStopped else { throw Self.stopped }
            // Its own task: `stop` ends git, never the adding after it.
            let preparing = Task { try await self.prepare(url, git: git) }
            self.preparing = preparing
            defer { self.preparing = nil }
            try await preparing.value
            return try await addProject(url.path, name, space)
        } catch {
            var failure = Self.explained(error)
            if await !BlockingIO.runToCompletion({ folder.remove() }) {
                logger.error("Couldn't remove everything a failed project left")
                failure.message += " Some of its files may still be in \(url.path)."
            }
            throw failure
        }
    }

    private func prepare(_ folder: URL, git: Bool) async throws {
        let environment = Git.hostEnvironment(await environment(), globalConfig: options.globalConfig)
        guard git else {
            // A project is its repository's root: adding the folder would add the repository around it.
            let inside: String
            do {
                inside = try await options.git.run(["rev-parse", "--is-inside-work-tree"], in: folder, environment: environment)
            } catch let error as GitError where error.stderr.contains("not a git repository") { return }
            guard !inside.hasPrefix("true") else {
                throw ProtocolError(
                    code: .invalidRequest, message: "\(folder.deletingLastPathComponent().path) is in a git repository. Turn on Git repository or choose another location.")
            }
            return
        }
        // No hooks (`reference-transaction` runs in `init` too), and below no signing: a prompt may show on a Mac nobody is at.
        let quiet = ["-c", "core.hooksPath=/dev/null"]
        try await options.git.run(quiet + ["init"], in: folder, environment: environment)
        // In the repository: an identity can depend on the folder (`includeIf`). Never one git makes up from the Mac's name.
        let configured = ["-c", "user.useConfigOnly=true"]
        for identity in ["GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"] {
            do {
                try await options.git.run(configured + ["var", identity], in: folder, environment: environment)
            } catch is GitError {
                throw ProtocolError(code: .gitIdentityMissing, message: "Git has no user.name and user.email on this host. Nothing was created.")
            }
        }
        try await options.git.run(
            quiet + configured + ["commit", "--allow-empty", "--no-gpg-sign", "--quiet", "-m", "Initial commit"],
            in: folder, environment: environment)
    }

    private static func explained(_ error: any Error) -> ProtocolError {
        switch error {
        case let error as ProtocolError: error
        case let error as GitError: ProtocolError(code: .gitFailed, message: error.description)
        case is CancellationError: stopped
        case is CommandTimedOut: ProtocolError(code: .gitFailed, message: "git took too long")
        default: ProtocolError(code: .internalError, message: error.localizedDescription)
        }
    }
}
