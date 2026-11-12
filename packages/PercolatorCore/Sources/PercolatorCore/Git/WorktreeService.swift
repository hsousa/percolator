import Foundation

public struct WorktreeInfo: Sendable, Equatable {
    public var path: String
    public var head: String?
    /// Short branch name (`main`, not `refs/heads/main`); nil when detached or bare.
    public var branch: String?
    public var isDetached: Bool
    public var isBare: Bool
    public var isLocked: Bool
    public var isPrunable: Bool
}

public struct WorktreeService: Sendable {
    let git: Git

    public init(git: Git = Git()) {
        self.git = git
    }

    /// Read-only git: `DiffComputer.readOnly` first (no `index.lock`, no repo-named fsmonitor or hooks, #527).
    /// Mutating calls (`worktree add`, `branch -d`, `apply`) use `git.run` and keep the repo's config and hooks.
    @discardableResult
    private func read(_ arguments: [String], in directory: URL) async throws -> String {
        try await git.run(DiffComputer.readOnly + arguments, in: directory)
    }

    public func isRepository(_ directory: URL) async -> Bool {
        let output = try? await read(["rev-parse", "--is-inside-work-tree"], in: directory)
        return output?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    public func repositoryRoot(_ directory: URL) async throws -> URL {
        let output = try await read(["rev-parse", "--show-toplevel"], in: directory)
        return URL(fileURLWithPath: output.trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
    }

    /// `-z` (git ≥ 2.36): NUL-terminated fields, so a path or lock reason holding a newline can't split a record.
    public func list(repository: URL) async throws -> [WorktreeInfo] {
        Self.parsePorcelain(try await read(["worktree", "list", "--porcelain", "-z"], in: repository))
    }

    /// Throws `GitError` unless `name` is a plain, valid branch name (not an option, `@{-1}` shorthand, etc.).
    public func validateBranchName(_ name: String, repository: URL) async throws {
        let resolved = try await git.run(["check-ref-format", "--branch", name], in: repository)
        // `@` alone passes `check-ref-format --branch` but is the alias for HEAD, so it is never a usable branch name.
        guard resolved.trimmingCharacters(in: .whitespacesAndNewlines) == name, name != "@" else {
            throw GitError(arguments: ["check-ref-format", "--branch", name], status: 1, stderr: "'\(name)' is not a valid branch name")
        }
    }

    /// True for the verdict `validateBranchName` gives on a bad name (`check-ref-format` exits 1, as does the echo
    /// mismatch it synthesizes); any other status (128: not a repository, say) means git itself failed.
    static func isInvalidNameVerdict(_ error: GitError) -> Bool {
        error.arguments.first == "check-ref-format" && error.status == 1
    }

    public func add(repository: URL, path: URL, branch: String, baseRef: String) async throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A checkout of a big repository (and its post-checkout hook) can legitimately outlast the usual deadline.
        try await git.run(
            ["worktree", "add", "-b", branch, "--end-of-options", path.path, baseRef], in: repository, timeout: .seconds(600)
        )
    }

    /// Checks out the existing local branch `branch` in a new worktree at `path`. A branch another worktree (or the
    /// main checkout) holds fails with a `GitError` for which `isAlreadyCheckedOut` is true.
    public func addExisting(repository: URL, path: URL, branch: String) async throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        // `--end-of-options` ends option parsing, so a branch named `-x` is a branch, never a flag.
        try await git.run(
            ["worktree", "add", "--end-of-options", path.path, branch], in: repository, timeout: .seconds(600)
        )
    }

    /// Renames the local branch `from` to `to`; a worktree that has it checked out follows. Fails when `to` exists
    /// or is not a valid branch name.
    public func renameBranch(repository: URL, from: String, to: String) async throws {
        try await validateBranchName(to, repository: repository)
        try await git.run(["branch", "-m", "--end-of-options", from, to], in: repository)
    }

    /// True when `error` is `git branch` refusing a name because that branch already exists (the `renameBranch` race).
    static func isBranchAlreadyExists(_ error: GitError) -> Bool {
        error.arguments.first == "branch" && error.stderr.contains("already exists")
    }

    /// The short name of the branch checked out in `worktree`; nil when HEAD is detached.
    public func currentBranch(worktree: URL) async throws -> String? {
        do {
            let output = try await read(["symbolic-ref", "--quiet", "HEAD"], in: worktree)
            let ref = output.trimmingCharacters(in: .whitespacesAndNewlines)
            // A HEAD outside refs/heads is not a branch; the full ref keeps a same-named tag from being confused with it.
            guard ref.hasPrefix("refs/heads/") else { return nil }
            let name = String(ref.dropFirst("refs/heads/".count))
            return name.isEmpty ? nil : name
        } catch let error as GitError where error.status == 1 {
            return nil
        }
    }

    /// Local branch names (`refs/heads`), sorted; empty for a repository with no commits.
    public func localBranches(repository: URL) async throws -> [String] {
        let output = try await read(["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads"], in: repository)
        return output.split(separator: "\n").map(String.init).sorted()
    }

    /// True when `error` is git refusing to check a branch out because another worktree already holds it.
    static func isAlreadyCheckedOut(_ error: GitError) -> Bool {
        error.stderr.contains("already checked out") || error.stderr.contains("is already used by worktree")
    }

    public func remove(repository: URL, path: URL, force: Bool) async throws {
        try await git.run(["worktree", "remove"] + (force ? ["--force"] : []) + ["--end-of-options", path.path], in: repository)
    }

    public func prune(repository: URL) async throws {
        try await git.run(["worktree", "prune"], in: repository)
    }

    /// `force == false` uses `-d`, which refuses to delete unmerged branches.
    public func deleteBranch(repository: URL, branch: String, force: Bool) async throws {
        try await git.run(["branch", force ? "-D" : "-d", "--end-of-options", branch], in: repository)
    }

    /// True when the local branch `branch` exists (it may have been deleted outside Percolator).
    public func branchExists(repository: URL, branch: String) async throws -> Bool {
        do {
            try await read(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: repository)
            return true
        } catch let error as GitError where error.status == 1 {
            return false
        }
    }

    /// True when `branch` is fully merged into the repository's current HEAD. Deliberately stricter than `git branch -d`,
    /// which also accepts a branch merged into its upstream: spec deviation, so archive refuses a branch that is only
    /// merged remotely until the person updates the base branch (or force-archives).
    public func isBranchMerged(repository: URL, branch: String) async throws -> Bool {
        let output = try await read(["branch", "--list", "--merged", "HEAD", "--end-of-options", branch], in: repository)
        return !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func hasUncommittedChanges(_ worktree: URL) async throws -> Bool {
        !(try await read(["status", "--porcelain"], in: worktree)).isEmpty
    }

    /// The commit `worktree`'s HEAD points at (full sha).
    public func headCommit(of worktree: URL) async throws -> String {
        try await read(["rev-parse", "--verify", "HEAD"], in: worktree).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Copies `source`'s uncommitted state into `destination` (a worktree at the same HEAD): the tracked diff against HEAD
    /// (staged and unstaged, binary included) applied to the working tree only (staged changes arrive unstaged), then every
    /// untracked file that isn't ignored, parent folders created, modes kept. Ignored files never. The diff goes through a
    /// temp file (in `patchDirectory`), never a `String`, so non-UTF-8 text survives. Throws on the first failure; the
    /// caller removes the destination worktree and branch.
    public func copyWorkingState(
        from source: URL, to destination: URL, patchDirectory: URL = FileManager.default.temporaryDirectory
    ) async throws {
        let fileManager = FileManager.default
        let patch = patchDirectory.appending(path: "percolator-copystate-\(UUID().uuidString).patch")
        defer { try? fileManager.removeItem(at: patch) }
        try await git.run(
            DiffComputer.readOnly + ["diff", "HEAD", "--binary", "--no-color", "--no-ext-diff", "--no-textconv", "--output=\(patch.path)"], in: source
        )
        let size = (try fileManager.attributesOfItem(atPath: patch.path)[.size] as? Int) ?? 0
        if size > 0 {
            try await git.run(["apply", "--whitespace=nowarn", "--", patch.path], in: destination)
        }
        let listing = try await read(["ls-files", "--others", "--exclude-standard", "-z"], in: source)
        // A trailing "/" is a nested repository git won't descend into: left alone.
        for path in listing.split(separator: "\0").map(String.init) where !path.hasSuffix("/") {
            let target = destination.appending(path: path)
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: source.appending(path: path), to: target)
        }
    }

    /// True when git tracks `file`. Fails closed: any error other than "not tracked" counts as tracked,
    /// because the answer decides whether the file is trusted. Letter case is ignored (`icase`): pathspecs are
    /// case-sensitive even with `core.ignorecase`, and a case-insensitive volume opens a tracked case variant (#516).
    public func isTracked(_ file: URL, repository: URL) async -> Bool {
        do {
            try await read(["ls-files", "--error-unmatch", "--", ":(literal,icase)\(file.path)"], in: repository)
            return true
        } catch let error as GitError where error.status == 1 {
            return false
        } catch {
            return true
        }
    }

    /// Parses `worktree list --porcelain -z`: each field ends in NUL, an empty field ends a record. Values are verbatim
    /// (a path may hold spaces or newlines).
    static func parsePorcelain(_ text: String) -> [WorktreeInfo] {
        var result: [WorktreeInfo] = []
        var current: WorktreeInfo?
        for line in text.split(separator: "\0", omittingEmptySubsequences: false) {
            if line.isEmpty {
                if let finished = current { result.append(finished) }
                current = nil
                continue
            }
            // Split at the first space only, keeping the value verbatim (a path may start with a space).
            let space = line.firstIndex(of: " ")
            let key = space.map { line[..<$0] } ?? line
            let value = space.map { String(line[line.index(after: $0)...]) }
            switch key {
            case "worktree":
                if let finished = current { result.append(finished) }
                current = WorktreeInfo(path: value ?? "", head: nil, branch: nil, isDetached: false, isBare: false, isLocked: false, isPrunable: false)
            case "HEAD":
                current?.head = value
            case "branch":
                current?.branch = value.map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst("refs/heads/".count)) : $0 }
            case "detached":
                current?.isDetached = true
            case "bare":
                current?.isBare = true
            case "locked":
                current?.isLocked = true
            case "prunable":
                current?.isPrunable = true
            default:
                break
            }
        }
        if let finished = current { result.append(finished) }
        return result
    }
}
