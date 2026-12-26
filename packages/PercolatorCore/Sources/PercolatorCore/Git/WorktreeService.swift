import Foundation
import PercolatorProtocol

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
    func read(_ arguments: [String], in directory: URL) async throws -> String {
        try await git.run(DiffComputer.readOnly + arguments, in: directory)
    }

    /// Ignored, untracked files of `repository`'s checkout matching `globs` (git pathspec globs, relative to its root), as
    /// root-relative paths (#1374). Files only: git lists each file inside an ignored folder, never descends a symlink.
    func ignoredFiles(repository: URL, globs: [String]) async throws -> [String] {
        guard !globs.isEmpty else { return [] }
        let output = try await read(
            ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--"] + globs.map { ":(top,glob)" + $0 }, in: repository
        )
        return output.split(separator: "\0").map(String.init)
    }

    public func isRepository(_ directory: URL) async -> Bool {
        let output = try? await read(["rev-parse", "--is-inside-work-tree"], in: directory)
        return output?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// Every `remote.<name>.url` of the repository (#1411), in config order (a remote with several URLs lists each), within
    /// `GitRemote`'s limits: out-of-bounds entries dropped, at most `GitRemote.maxPerProject`. None configured: `[]`.
    func remotes(repository: URL) async throws -> [GitRemote] {
        let output: String
        do {
            output = try await read(["config", "-z", "--get-regexp", #"^(remote\..*\.url|url\..*\.insteadof)$"#], in: repository)
        } catch let error as GitError where error.status == 1 {
            return []
        }
        // `-z`: each entry is `key\nvalue\0`; a key is `remote.<name>.url` (the name may hold dots) or
        // `url.<base>.insteadof` (git lowercases the section and variable, never the name or base).
        var urls: [(name: String, url: String)] = []
        var rewrites: [(prefix: String, base: String)] = []
        for entry in output.split(separator: "\0") {
            guard let newline = entry.firstIndex(of: "\n") else { continue }
            let key = entry[..<newline], value = String(entry[entry.index(after: newline)...])
            if key.hasPrefix("remote."), key.hasSuffix(".url") {
                urls.append((String(key.dropFirst("remote.".count).dropLast(".url".count)), value))
            } else if key.hasPrefix("url."), key.hasSuffix(".insteadof"), !value.isEmpty {
                rewrites.append((value, String(key.dropFirst("url.".count).dropLast(".insteadof".count))))
            }
        }
        let remotes = urls.compactMap { name, url -> GitRemote? in
            let url = GitRemote.withoutCredentials(Self.rewritten(url, by: rewrites))
            return GitRemote.isAcceptable(name: name, url: url) ? GitRemote(name: name, url: url) : nil
        }
        return Array(remotes.prefix(GitRemote.maxPerProject))
    }

    /// What `gh repo set-default` wrote, by remote name: `base` (that remote's repository) or another `owner/repo` (#1616).
    /// Empty when unset or unreadable.
    func ghDefaults(repository: URL) async -> [String: String] {
        guard let output = try? await read(["config", "-z", "--get-regexp", #"^remote\..*\.gh-resolved$"#], in: repository) else { return [:] }
        return output.split(separator: "\0").reduce(into: [:]) { result, entry in
            guard let newline = entry.firstIndex(of: "\n") else { return }
            result[String(entry[..<newline].dropFirst("remote.".count).dropLast(".gh-resolved".count))] = String(entry[entry.index(after: newline)...])
        }
    }

    /// `url` as git dials it: the longest matching `url.<base>.insteadOf` prefix replaced by its base.
    static func rewritten(_ url: String, by rewrites: [(prefix: String, base: String)]) -> String {
        guard let rule = rewrites.filter({ url.hasPrefix($0.prefix) }).max(by: { $0.prefix.count < $1.prefix.count }) else {
            return url
        }
        return rule.base + url.dropFirst(rule.prefix.count)
    }

    public func repositoryRoot(_ directory: URL) async throws -> URL {
        let output = try await read(["rev-parse", "--show-toplevel"], in: directory)
        return URL(fileURLWithPath: output.trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
    }

    static let listAttempts = 5

    /// `-z` (git ≥ 2.36): NUL-terminated fields, so a path or lock reason holding a newline can't split a record.
    /// Retried when an entry went away under git (#1335): a failed list reads as "can't tell what is in use".
    public func list(repository: URL) async throws -> [WorktreeInfo] {
        var attempt = 1
        while true {
            do {
                return Self.parsePorcelain(try await read(["worktree", "list", "--porcelain", "-z"], in: repository))
            } catch let error as GitError where attempt < Self.listAttempts && Self.isEntryReadFailure(error) {
                attempt += 1
            }
        }
    }

    /// True when git died reading `.git/worktrees` or a file under it: a concurrent `worktree prune` or remove (ours or
    /// an agent's) deletes entries while `worktree list` walks them.
    private static func isEntryReadFailure(_ error: GitError) -> Bool {
        error.status == 128 && (error.stderr.contains("worktrees/") || error.stderr.contains("worktrees'"))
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
            ["worktree", "add", "--no-track", "-b", branch, "--end-of-options", path.path, baseRef], in: repository,
            timeout: .seconds(600)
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

    /// `force == false` uses `-d`, which refuses to delete unmerged branches by its own rule (HEAD, or the branch's own
    /// upstream), not `mergedTip`'s. When it refuses and `verifiedTip` is the tip `mergedTip` found merged (#656), the
    /// branch is deleted at exactly that tip (`update-ref -d`, compare-and-delete: a commit landing since keeps it) with
    /// its `branch.<name>` config, unless a worktree still has it checked out. Without `verifiedTip`, `-d`'s refusal stands.
    public func deleteBranch(repository: URL, branch: String, force: Bool, verifiedTip: String? = nil) async throws {
        do {
            try await git.run(["branch", force ? "-D" : "-d", "--end-of-options", branch], in: repository)
        } catch let error as GitError where !force {
            guard let verifiedTip,
                  try await !list(repository: repository).contains(where: { $0.branch == branch }) else { throw error }
            try await git.run(["update-ref", "-d", "refs/heads/\(branch)", verifiedTip], in: repository)
            // What `branch -d` would also have removed: a later branch of that name must not inherit a stale upstream.
            _ = try? await git.run(["config", "--remove-section", "branch.\(branch)"], in: repository)
        }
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

    /// True when `branch` is merged by `mergedTip`'s rule.
    public func isBranchMerged(repository: URL, branch: String, baseRef: String = "HEAD") async throws -> Bool {
        try await mergedTip(repository: repository, branch: branch, baseRef: baseRef) != nil
    }

    /// `branch`'s tip (full sha) when it is merged, else nil (#656). Merged = an ancestor of the main checkout's `HEAD`,
    /// or of a remote-tracking ref of the base (`mergeTargets`): a worktree flow that pushes `<sha>:main` never moves
    /// the main checkout, so `HEAD` alone calls every landed branch unmerged. Reads remote-tracking refs as they are,
    /// never fetches. The tip lets the branch delete act on exactly what was checked (`deleteBranch(verifiedTip:)`).
    public func mergedTip(repository: URL, branch: String, baseRef: String = "HEAD") async throws -> String? {
        let tip = try await read(["rev-parse", "--verify", "--end-of-options", "refs/heads/\(branch)^{commit}"], in: repository)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if try await isAncestor(tip, of: "HEAD", repository: repository) { return tip }
        for target in await mergeTargets(baseRef: baseRef, repository: repository) {
            if try await isAncestor(tip, of: target, repository: repository) { return tip }
        }
        return nil
    }

    /// The remote-tracking refs a branch made from `baseRef` lands on, each once: `baseRef` itself when it is one
    /// (`origin/main`), its upstream (`main` -> `origin/main`), the main checkout's branch's upstream (a `baseRef` that
    /// is a commit: forks; or `HEAD`, resolved now), and the remote's default branch (`origin/HEAD`, set by clone: the
    /// main checkout may have moved to another branch since). Only `refs/remotes/`: a local ref proves nothing landed.
    /// Any git failure drops that candidate (fails toward "unmerged").
    func mergeTargets(baseRef: String, repository: URL) async -> [String] {
        var targets: [String] = []
        for candidate in [baseRef, "\(baseRef)@{upstream}", "HEAD@{upstream}", "refs/remotes/origin/HEAD"] {
            guard let ref = try? await read(
                ["rev-parse", "--symbolic-full-name", "--verify", "--quiet", "--end-of-options", candidate], in: repository
            ).trimmingCharacters(in: .whitespacesAndNewlines),
                ref.hasPrefix("refs/remotes/"), !targets.contains(ref) else { continue }
            targets.append(ref)
        }
        return targets
    }

    func isAncestor(_ commit: String, of ref: String, repository: URL) async throws -> Bool {
        do {
            try await read(["merge-base", "--is-ancestor", commit, ref], in: repository)
            return true
        } catch let error as GitError where error.status == 1 {
            return false
        }
    }

    /// True for a ref read relative to a checkout's own `HEAD` (`HEAD`, `@`, `HEAD~1`, `@^`, `@{upstream}`, …): a
    /// worktree's base stored so reads against the worktree's tip there and moves with it (#1282).
    public static func isHeadRelative(_ ref: String) -> Bool {
        ref == "HEAD" || ref == "@" || ["HEAD~", "HEAD^", "HEAD@{", "@~", "@^", "@{"].contains { ref.hasPrefix($0) }
    }

    /// Commits on `worktree`'s `HEAD` not on `base`; nil when either can't be read.
    public func commitsAhead(of base: String, in worktree: URL) async -> Int? {
        guard !base.hasPrefix("-"),
              let output = try? await read(["rev-list", "--count", "\(base)..HEAD", "--"], in: worktree) else { return nil }
        return Int(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `repository`'s default branch as a base ref: a local `main` or `master`, else the remote's default (`origin/HEAD`,
    /// as `origin/<name>`); nil when there is none. Never the main checkout's `HEAD`: it moves.
    public func defaultBranch(repository: URL) async -> String? {
        for name in ["main", "master"]
        where (try? await read(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)^{commit}"], in: repository)) != nil {
            return name
        }
        guard let output = try? await read(
            ["rev-parse", "--abbrev-ref", "--verify", "--quiet", "refs/remotes/origin/HEAD"], in: repository
        ) else { return nil }
        let name = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name.hasPrefix("-") ? nil : name
    }

    /// `ref` resolved to a full commit sha in `repository` (so `HEAD` is the main checkout's, not a slot's own).
    public func resolveCommit(_ ref: String, repository: URL) async throws -> String {
        try await read(["rev-parse", "--verify", "--end-of-options", "\(ref)^{commit}"], in: repository)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Drops every change in `worktree`: tracked edits (`reset --hard`) and untracked files and folders (`clean -fd`).
    /// Ignored files stay (a pooled slot's build caches, #748).
    public func discardChanges(in worktree: URL) async throws {
        try await git.run(["reset", "--hard", "--quiet"], in: worktree)
        try await git.run(["clean", "-f", "-d", "--quiet"], in: worktree)
    }

    /// Checks out a new branch `branch` at `commit` in the existing worktree `worktree`.
    public func switchToNewBranch(_ branch: String, at commit: String, in worktree: URL) async throws {
        try await git.run(["switch", "--quiet", "--discard-changes", "-c", branch, "--end-of-options", commit], in: worktree, timeout: .seconds(600))
    }

    /// Checks out the existing local `branch` in `worktree`; `isAlreadyCheckedOut` when another worktree holds it.
    public func switchToBranch(_ branch: String, in worktree: URL) async throws {
        try await git.run(["switch", "--quiet", "--discard-changes", "--no-guess", "--end-of-options", branch], in: worktree, timeout: .seconds(600))
    }

    /// Detaches `worktree`'s HEAD (files untouched), so its branch can be checked out or deleted elsewhere.
    public func detach(_ worktree: URL) async throws {
        try await git.run(["switch", "--quiet", "--detach"], in: worktree)
    }

    /// Deletes the ignored files in `worktree` matching any of `pathspecs` (git pathspecs, relative to it); returns how many.
    /// Lists files one by one (`ls-files -o -i`): `git clean -X` with a pathspec removes a whole ignored folder holding a
    /// match (`.build/` for `*.profraw`), the cache the pool keeps. Nested repositories (trailing `/`) are left alone.
    @discardableResult
    public func deleteIgnored(matching pathspecs: [String], in worktree: URL) async throws -> Int {
        guard !pathspecs.isEmpty else { return 0 }
        let listing = try await read(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--"] + pathspecs, in: worktree)
        var removed = 0
        for path in listing.split(separator: "\0").map(String.init) where !path.hasSuffix("/") {
            let target = worktree.appending(path: path)
            // `removeItem` on the listed path itself: a symlink goes, never what it points at.
            try FileManager.default.removeItem(at: target)
            removed += 1
        }
        return removed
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
