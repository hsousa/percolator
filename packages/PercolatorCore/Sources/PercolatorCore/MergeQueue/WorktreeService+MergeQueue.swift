import Darwin
import Foundation

/// The merge queue's git (ADR 0061). Nothing here can force a push or move the main checkout
/// (`+ProjectFolder` does, forward only).
extension WorktreeService {
    static let queueNetworkTimeout: Duration = .seconds(300)
    private static let maxLandingFileBytes = 1024 * 1024
    static let queueCheckoutTimeout: Duration = .seconds(600)

    enum RebaseResult: Sendable, Equatable {
        /// The rebased tip; the submitted commit itself when it already sits on the base.
        case rebased(String)
        case failed(files: [String], output: String)
    }

    enum LandedMove: Sendable, Equatable {
        case moved
        /// The checkout has other work, or git refused; nothing changed.
        case kept(String)
    }

    func remoteNames(repository: URL) async throws -> [String] {
        try await read(["remote"], in: repository).split(separator: "\n").map(String.init)
    }

    /// The remote's default branch as git recorded it at the clone; nil without one.
    func recordedDefaultBranch(_ remote: String, repository: URL) async -> String? {
        let prefix = "refs/remotes/\(remote)/"
        let ref = (try? await read(["symbolic-ref", "--quiet", "\(prefix)HEAD"], in: repository))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ref.flatMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil }
    }

    /// Every place `remote`'s pushes go: git pushes to each one configured.
    func pushURLs(remote: String, repository: URL) async throws -> [String] {
        try await read(["remote", "get-url", "--push", "--all", "--end-of-options", remote], in: repository).split(separator: "\n").map(String.init)
    }

    /// The branch the remote itself calls its default; nil when it names none (a detached or unborn `HEAD`).
    func remoteDefaultBranch(_ remote: String, repository: URL, timeout: Duration = queueNetworkTimeout) async throws -> String? {
        let output = try await git.run(
            ["ls-remote", "--symref", "--end-of-options", remote, "HEAD"], in: repository, timeout: timeout,
            environment: Git.unattended)
        for line in output.split(separator: "\n") where line.hasPrefix("ref: refs/heads/") {
            return line.dropFirst("ref: refs/heads/".count).split(separator: "\t").first.map(String.init)
        }
        return nil
    }

    /// Reads the target branch into its remote-tracking ref; its commit. Another fetch of it at the same moment (the person's,
    /// Update beside a landing) makes git fail on the ref, not on the remote: tried again.
    func fetchTarget(_ target: MergeQueueTarget, repository: URL) async throws -> String {
        for _ in 0..<2 {
            do {
                return try await fetchTargetOnce(target, repository: repository)
            } catch let error as GitError where Self.lostTheRef(error.stderr) { continue }
        }
        return try await fetchTargetOnce(target, repository: repository)
    }

    static func lostTheRef(_ stderr: String) -> Bool { stderr.contains("cannot lock ref") || stderr.contains("unable to update local ref") }

    private func fetchTargetOnce(_ target: MergeQueueTarget, repository: URL) async throws -> String {
        try await git.run(
            [
                "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--no-write-fetch-head", "--no-auto-gc",
                "--end-of-options", target.remote, "+refs/heads/\(target.branch):\(target.trackingRef)",
            ],
            in: repository, timeout: Self.queueNetworkTimeout, environment: Git.unattended)
        return try await resolveCommit(target.trackingRef, repository: repository)
    }

    /// Whether the target's remote isn't configured any more, or answers that it has no such branch. An unreachable one: false.
    func isGone(_ target: MergeQueueTarget, repository: URL) async -> Bool {
        if let names = try? await remoteNames(repository: repository), !names.contains(target.remote) { return true }
        let heads = try? await git.run(
            ["ls-remote", "--heads", "--end-of-options", target.remote, "refs/heads/\(target.branch)"], in: repository,
            timeout: Self.queueNetworkTimeout, environment: Git.unattended)
        return heads?.isEmpty == true
    }

    /// The commit a target was last fetched at; nil before the first fetch.
    func fetchedCommit(_ target: MergeQueueTarget, repository: URL) async throws -> String? {
        let output = try await read(["for-each-ref", "--format=%(refname) %(objectname)", target.trackingRef], in: repository)
        return output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ")
            return parts.count == 2 && parts[0] == target.trackingRef ? String(parts[1]) : nil
        }.first
    }

    /// The `mergeQueue` tables of the config files in `commit`, lowest first (ADR 0063). Only regular files under their exact
    /// names, as git has them; one that can't be read says nothing, so a check it set is missed and asked about.
    func landingFiles(at commit: String, repository: URL) async throws -> [MergeQueueConfig] {
        var tables: [MergeQueueConfig] = []
        for name in [ConfigLoader.repositoryFileName, ConfigLoader.localFileName] {
            // `<mode> blob <id> <size>\t<name>`
            let entry = try await read(["ls-tree", "-z", "-l", "--full-tree", commit, "--", name], in: repository)
            let fields = entry.prefix { $0 != "\t" }.split(separator: " ")
            guard fields.count == 4, fields[0].hasPrefix("100"), fields[1] == "blob" else { continue }
            // `BAD`: git knows the file but doesn't have it. Never read as "says nothing".
            guard let size = Int(fields[3]) else {
                throw MergeQueue.Halt(reason: .internalFailure, message: "git doesn't have \(name) of \(commit)")
            }
            guard size <= Self.maxLandingFileBytes else { continue }
            let text = try await read(["cat-file", "blob", String(fields[2])], in: repository)
            if let table = LandingSettings.table(of: Data(text.utf8)) { tables.append(table) }
        }
        return tables
    }

    func mergeBase(_ first: String, _ second: String, repository: URL) async throws -> String {
        try await read(["merge-base", first, second], in: repository).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Keeps a submitted commit from being pruned while it waits (its branch may move on).
    func keepSubmitted(_ commit: String, entry: String, repository: URL) async throws {
        try await git.run(["update-ref", MergeQueueEntry.ref(entry), commit], in: repository)
    }

    func releaseSubmitted(entry: String, repository: URL) async throws {
        try await git.run(["update-ref", "-d", MergeQueueEntry.ref(entry)], in: repository)
    }

    /// Whether `commit` is in `tip`'s history. A commit git no longer has (pruned) isn't: `tip`'s history is all there.
    func holds(_ tip: String, _ commit: String, repository: URL) async throws -> Bool {
        do {
            try await read(["cat-file", "-e", "\(commit)^{commit}"], in: repository)
        } catch is GitError {
            return false
        }
        return try await isAncestor(commit, of: tip, repository: repository)
    }

    /// Whether `folder` is the root of a worktree `repository` lists. Asked before anything is reset or cleaned there: in
    /// a folder that lost its `.git`, git works on the repository around it.
    func isLinkedWorktree(_ folder: URL, repository: URL) async throws -> Bool {
        let path = folder.canonicalized.path
        guard path != repository.canonicalized.path, FileManager.default.fileExists(atPath: folder.appending(path: ".git").path),
              try await list(repository: repository).contains(where: { URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path == path })
        else { return false }
        return try await repositoryRoot(folder).canonicalized.path == path
    }

    func addDetached(repository: URL, path: URL, commit: String) async throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await git.run(
            ["worktree", "add", "--detach", "--end-of-options", path.path, commit], in: repository, timeout: Self.queueCheckoutTimeout)
    }

    /// `worktree` at `commit`, whatever an earlier run left (a rebase cut short, changes, untracked files); ignored files stay.
    func resetDetached(_ worktree: URL, to commit: String) async throws {
        // Fails when none is under way.
        _ = try? await git.run(["rebase", "--quit"], in: worktree)
        try await git.run(["reset", "--hard", "--quiet"], in: worktree)
        try await git.run(["checkout", "--quiet", "--force", "--detach", commit, "--"], in: worktree, timeout: Self.queueCheckoutTimeout)
        // Twice `-f`: a repository a command cloned there goes too.
        try await git.run(["clean", "-f", "-f", "-d", "--quiet"], in: worktree, timeout: Self.queueCheckoutTimeout)
    }

    /// Rebases the detached `worktree` (at `commit`) onto `base`. Commits stay as submitted: no squashing, merges kept,
    /// and never a recorded conflict resolution applied unseen. `--no-update-refs`: a person's `rebase.updateRefs` would
    /// move the session's branches. `environment`: a terminal's, so a signing program or merge driver is found. Throws when
    /// git stops for anything but a conflict: that isn't the work's fault.
    func rebaseDetached(
        _ worktree: URL, commit: String, onto base: String, environment: [String: String] = [:]
    ) async throws -> RebaseResult {
        if try await isAncestor(base, of: commit, repository: worktree) { return .rebased(commit) }
        do {
            try await git.run(
                [
                    "-c", "rerere.enabled=false", "rebase", "--no-autosquash", "--no-autostash", "--no-update-refs", "--no-fork-point",
                    "--rebase-merges", "--empty=drop", base,
                ],
                in: worktree, timeout: Self.queueCheckoutTimeout,
                environment: environment.merging(["GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true"]) { _, own in own })
        } catch let error as GitError {
            let files = (try? await read(["diff", "--name-only", "-z", "--diff-filter=U"], in: worktree)) ?? ""
            guard !files.isEmpty else { throw error }
            return .failed(files: files.split(separator: "\0").map(String.init), output: error.stdout + error.stderr)
        }
        return .rebased(try await headCommit(of: worktree))
    }

    /// `git push` of exactly `commit` to the target branch: no `+`, no force option, nothing but that branch (whatever
    /// `push.*` says).
    static func pushArguments(_ commit: String, to target: MergeQueueTarget) -> [String] {
        [
            "push", "--porcelain", "--no-follow-tags", "--recurse-submodules=no", "--end-of-options", target.remote,
            "\(commit):refs/heads/\(target.branch)",
        ]
    }

    /// Moves a linked worktree still at `submitted` with nothing uncommitted to `landed`, its branch with it. The ref
    /// moves by compare-and-swap, so a commit made meanwhile is never dropped; `read-tree -m -u` refuses to touch a file
    /// changed meanwhile, and the ref then goes back. A move cut short by a restart is finished.
    func moveToLanded(_ worktree: URL, submitted: String, landed: String, repository: URL) async throws -> LandedMove {
        guard try await isLinkedWorktree(worktree, repository: repository) else { return .kept("not a linked worktree") }
        let head = try await headCommit(of: worktree)
        if head == landed {
            if submitted == landed { return .moved }
            guard try await holdsExactly(submitted, in: worktree) else { return .moved }
        } else {
            guard head == submitted else { return .kept("the checkout has other commits") }
            guard try await !hasUncommittedChanges(worktree) else { return .kept("the checkout has uncommitted changes") }
            if let file = try await fileInTheWay(of: landed, from: submitted, in: worktree) { return .kept("\(file) is in the way") }
            try await git.run(["update-ref", "-m", "merge queue: landed", "HEAD", landed, submitted], in: worktree)
        }
        // `read-tree` takes a stale stat (a file touched, not changed) for a change; fails when something did change.
        _ = try? await git.run(["update-index", "-q", "--refresh"], in: worktree)
        do {
            try await git.run(["read-tree", "-m", "-u", submitted, landed], in: worktree, timeout: Self.queueCheckoutTimeout)
        } catch {
            try await git.run(["update-ref", "-m", "merge queue: not moved", "HEAD", submitted, landed], in: worktree)
            return .kept("the checkout's files changed")
        }
        return .moved
    }

    /// An untracked file where `landed` brings one of its own. git overwrites it when it is ignored and refuses otherwise.
    func fileInTheWay(of landed: String, from submitted: String, in worktree: URL) async throws -> String? {
        func paths(_ filter: String) async throws -> [String] {
            try await read(["diff", "--name-only", "-z", "--no-renames", "--no-ext-diff", "--diff-filter=\(filter)", submitted, landed], in: worktree)
                .split(separator: "\0").map(String.init)
        }
        let added = try await paths("A")
        // Tracked until now, so theirs to replace; compared without case, as a renamed `a` is still there as `A`.
        let deleted = Set(try await paths("D").map { $0.lowercased() })
        return await BlockingIO.runToCompletion {
            func isInTheWay(_ path: String, isFile: Bool) -> Bool {
                var info = stat()
                guard lstat(worktree.path + "/" + path, &info) == 0, isFile || info.st_mode & S_IFMT != S_IFDIR else { return false }
                if deleted.contains(path.lowercased()) { return false }
                guard info.st_mode & S_IFMT == S_IFDIR else { return true }
                // A folder whose every file is tracked and goes makes room; one holding anything else doesn't.
                let root = worktree.path + "/" + path
                for inner in FileManager.default.enumerator(atPath: root) ?? .init() {
                    guard let inner = inner as? String, lstat(root + "/" + inner, &info) == 0, info.st_mode & S_IFMT != S_IFDIR else { continue }
                    if !deleted.contains("\(path)/\(inner)".lowercased()) { return true }
                }
                return false
            }
            for path in added {
                if isInTheWay(path, isFile: true) { return path }
                var folder = path[...]
                while let slash = folder.lastIndex(of: "/") {
                    folder = folder[..<slash]
                    if isInTheWay(String(folder), isFile: false) { return String(folder) }
                }
            }
            return nil
        }
    }

    /// Index and tracked files are `commit`'s.
    private func holdsExactly(_ commit: String, in worktree: URL) async throws -> Bool {
        do {
            try await read(["diff", "--quiet", "--no-ext-diff", "--no-textconv", commit, "--"], in: worktree)
            try await read(["diff", "--quiet", "--cached", "--no-ext-diff", "--no-textconv", commit, "--"], in: worktree)
        } catch let error as GitError where error.status == 1 {
            return false
        }
        return true
    }
}

/// How a push ended, from git's own report (`--porcelain`) and event trace.
enum PushReport {
    /// Whether the `pre-push` hook of the push traced in `trace` (`GIT_TRACE2_EVENT`) failed. The exit code can't tell: a
    /// refusing hook and some broken connections both end in 1. Git commands inside the hook trace into the same file,
    /// under session ids holding a `/`.
    static func hookRefused(trace: Data) -> Bool {
        struct Event: Decodable {
            var event: String
            var sid: String
            var childID: Int?
            var hookName: String?
            var code: Int?

            enum CodingKeys: String, CodingKey {
                case event, sid, code
                case childID = "child_id"
                case hookName = "hook_name"
            }
        }
        let decoder = JSONDecoder()
        var hooks: Set<Int> = []
        for line in trace.split(separator: 0x0A) {
            guard let event = try? decoder.decode(Event.self, from: Data(line)), !event.sid.contains("/"), let child = event.childID else { continue }
            if event.event == "child_start", event.hookName == "pre-push" { hooks.insert(child) }
            if event.event == "child_exit", hooks.contains(child), event.code != 0 { return true }
        }
        return false
    }

    /// The remote's verdict on the pushed branch, when it gave one.
    enum Verdict: Equatable {
        /// `[rejected]`: not a fast-forward, the branch moved.
        case moved
        /// `[remote rejected]`: the server's own rule or hook.
        case refused
    }

    static func verdict(output: String) -> Verdict? {
        for line in output.split(separator: "\n") where line.hasPrefix("!\t") {
            if line.contains("\t[remote rejected]") { return .refused }
            if line.contains("\t[rejected]") { return .moved }
        }
        return nil
    }
}
