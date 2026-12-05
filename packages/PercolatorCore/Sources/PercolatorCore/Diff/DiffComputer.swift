import CryptoKit
import Foundation
import PercolatorProtocol

/// What a diff is measured against: a revision git understands and a short label for the person. `to` is the commit the
/// diff ends at (one commit's own diff, #1154); nil = the work tree.
struct DiffBase: Equatable, Sendable {
    let revision: String
    let label: String
    var to: String?

    init(revision: String, label: String, to: String? = nil) {
        self.revision = revision
        self.label = label
        self.to = to
    }
}

/// Runs git for a session's diff. Stateless: `DiffService` decides when to ask.
struct DiffComputer: Sendable {
    /// git's built-in empty tree: the base of a repository with no commits yet.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    let git: Git
    let maxFiles: Int
    let maxFileBytes: Int

    init(git: Git = Git(), maxFiles: Int = 500, maxFileBytes: Int = 512 * 1024) {
        self.git = git
        self.maxFiles = maxFiles
        self.maxFileBytes = maxFileBytes
    }

    /// Global options for every git the diff runs: it only reads, so it must never take `index.lock` and make an agent's
    /// `git commit` fail. `diff` ignores `--no-optional-locks` and writes refreshed stat info back to the index unless
    /// `diff.autoRefreshIndex` is off; its numstat still leaves out files whose content didn't change.
    /// It never runs code the repo's own config names (#527, ADR 0007): a folder delivered with its `.git` could point
    /// `core.fsmonitor` (run by anything reading the index) or `core.hooksPath` at a script. Diffs add `--no-ext-diff`
    /// and `--no-textconv`.
    static let readOnly = [
        "--no-optional-locks", "-c", "diff.autoRefreshIndex=false", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
    ]

    /// Runs read-only git (`readOnly` first) in `workspace`.
    func read(_ arguments: [String], in workspace: URL) async throws -> String {
        try await git.run(Self.readOnly + arguments, in: workspace)
    }

    /// The git directory and common directory when they live outside the workspace (a linked worktree): its HEAD, index
    /// and the shared refs are there, not under the workspace's `.git` file. The worktree's own directory keeps HEAD, index
    /// and refs; the common directory (when it is another one) is `shared`: the main checkout and every other worktree
    /// write its HEAD and index, so only its refs count.
    func externalGitDirs(of workspace: URL) async -> (own: [URL], shared: [URL]) {
        let root = workspace.canonicalized.path
        func resolve(_ flag: String) async -> URL? {
            guard let output = try? await read(["rev-parse", flag], in: workspace) else { return nil }
            let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let url = (text.hasPrefix("/") ? URL(fileURLWithPath: text) : workspace.appending(path: text)).canonicalized
            return url.path.hasPrefix(root + "/") ? nil : url
        }
        let own = await resolve("--absolute-git-dir")
        let common = await resolve("--git-common-dir")
        return (own.map { [$0] } ?? [], common.flatMap { $0 == own ? nil : [$0] } ?? [])
    }

    // MARK: Base

    /// What a worktree's work is measured from (#1282): `baseRef` and its upstream when it has one (`main` →
    /// `refs/remotes/origin/main`). Work lands on the upstream (a pushed `<sha>:main`, a PR merged remotely) while the
    /// local base may stay behind: a branch rebased onto the upstream would otherwise count the landed commits as its
    /// own. Nil for a `baseRef` that could read as an option.
    func baseTargets(_ baseRef: String, in workspace: URL) async -> [String]? {
        // baseRef comes from config and branch names: never let it be read as an option.
        guard !baseRef.isEmpty, !baseRef.hasPrefix("-") else { return nil }
        let upstream = try? await read(
            ["rev-parse", "--symbolic-full-name", "--verify", "--quiet", "--end-of-options", "\(baseRef)@{upstream}"], in: workspace
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let upstream, upstream.hasPrefix("refs/remotes/") else { return [baseRef] }
        return [baseRef, upstream]
    }

    /// A worktree session compares against the merge-base of `HEAD` and `baseTargets` (so its committed work shows as well as
    /// its uncommitted work); a root session against the merge-base of `startHead` (where it started, #1154) and `HEAD`,
    /// which is the start itself unless the checkout moved off it (reset, rebase, branch switch), else against `HEAD`.
    /// Never throws: anything unresolvable falls back to `HEAD`, and a repository without commits to the empty tree.
    func base(workspace: URL, isWorktree: Bool, baseRef: String, startHead: String? = nil) async -> DiffBase {
        guard let resolved = try? await read(["rev-parse", "--verify", "--quiet", "HEAD"], in: workspace) else {
            return DiffBase(revision: Self.emptyTree, label: "empty")
        }
        // HEAD's commit id, not the name: the summary, its hunks and blobs read one fixed commit, and a HEAD that moves
        // under an untouched file (amend, reset) changes that file's hash.
        let commit = resolved.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = DiffBase(revision: !commit.isEmpty && commit.allSatisfy(\.isHexDigit) ? commit : "HEAD", label: "HEAD")
        // baseRef comes from config and branch names: never let it be read as an option. A start is a full commit id.
        let others: [String]
        if isWorktree {
            guard let targets = await baseTargets(baseRef, in: workspace) else { return head }
            others = targets
        } else {
            guard let startHead, DiffCommit.isValidSHA(startHead) else { return head }
            others = [startHead]
        }
        // With the upstream: the nearest ancestor of HEAD on either, so nothing already on the base counts.
        guard let output = try? await read(["merge-base", "HEAD"] + others, in: workspace) else { return head }
        let id = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.allSatisfy(\.isHexDigit) else { return head }
        return DiffBase(revision: id, label: String(id.prefix(7)))
    }

    // MARK: Summary

    /// The changed files from `base` to the work tree, or (`base.to`) to that commit: then nothing untracked counts and
    /// nothing in the work tree is read.
    func summary(workspace: URL, base: DiffBase) async throws -> (files: [DiffFileSummary], truncated: Bool) {
        let common = ["diff", "-z", "-M", "--no-color", "--no-ext-diff", "--no-textconv"]
        let range = [base.revision] + (base.to.map { [$0] } ?? []) + ["--"]
        let tracksUntracked = base.to == nil
        async let numstat = read(common + ["--numstat"] + range, in: workspace)
        async let nameStatus = read(common + ["--name-status"] + range, in: workspace)
        async let untracked = tracksUntracked ? read(["ls-files", "--others", "--exclude-standard", "-z"], in: workspace) : ""
        let (counts, statuses, others) = try await (numstat, nameStatus, untracked)
        // Stats every listed file and reads untracked ones: on the I/O queue, never a cooperative thread (#649).
        return try await BlockingIO.run {
            summarize(counts: counts, statuses: statuses, others: others, workspace: workspace, base: base)
        }
    }

    private func summarize(
        counts: String, statuses: String, others: String, workspace: URL, base: DiffBase
    ) -> (files: [DiffFileSummary], truncated: Bool) {
        let statusByPath = Dictionary(
            DiffParser.parseNameStatus(statuses).map { ($0.path, $0.status) }, uniquingKeysWith: { first, _ in first }
        )
        let files: [DiffFileSummary] = DiffParser.parseNumstat(counts).map { entry in
            let status = statusByPath[entry.path] ?? .modified
            return DiffFileSummary(
                path: entry.path, oldPath: entry.oldPath, status: status, additions: entry.additions, deletions: entry.deletions,
                isBinary: entry.isBinary, tooLarge: entry.additions + entry.deletions > maxFileBytes / 40,
                // A commit's file never changes: no work-tree stat, the range alone keys it.
                hash: Self.token(
                    entry.path, status, entry.additions, entry.deletions, base.to == nil ? workspace.appending(path: entry.path) : nil,
                    base: base.to.map { "\(base.revision)..\($0)" } ?? base.revision
                )
            )
        }
        // Cut the combined, sorted list first so untracked files past the cap are never read. A trailing "/" is a nested
        // repository (git lists it as a directory): its contents aren't ours to diff.
        let untrackedPaths = others.split(separator: "\0", omittingEmptySubsequences: true).map(String.init).filter { !$0.hasSuffix("/") }
        var entries: [(path: String, tracked: DiffFileSummary?)] = files.map { ($0.path, $0) } + untrackedPaths.map { ($0, nil) }
        entries.sort { $0.path < $1.path }
        let kept = entries.prefix(maxFiles).map { $0.tracked ?? untrackedSummary($0.path, in: workspace) }
        return (Array(kept), entries.count > maxFiles)
    }

    private func untrackedSummary(_ path: String, in workspace: URL) -> DiffFileSummary {
        let url = workspace.appending(path: path)
        var additions = 0
        var isBinary = false
        var tooLarge = false
        switch Self.readRegularFile(at: url, maxBytes: maxFileBytes) {
        case let .content(data):
            isBinary = data.prefix(8000).contains(0)
            if !isBinary { additions = Self.lineCount(data) }
        case .tooLarge:
            tooLarge = true
        case .notRegular, .unreadable:
            break
        }
        return DiffFileSummary(
            path: path, status: .untracked, additions: additions, deletions: 0, isBinary: isBinary, tooLarge: tooLarge,
            hash: Self.token(path, .untracked, additions, 0, url, base: nil)
        )
    }

    /// What `readRegularFile` found.
    enum RegularFileRead: Equatable {
        case content(Data)
        case tooLarge
        /// A symlink (never followed), FIFO, device, directory or socket: not ours to read.
        case notRegular
        /// Could not be opened or read (errno).
        case unreadable(Int32)
    }

    /// Reads a working-tree file without trusting what it was a moment ago: opens it `O_NOFOLLOW` (a symlink is never
    /// followed, and a swap for one between listing and reading can't leak its target), `O_NONBLOCK` (a FIFO swapped in can't
    /// block the open) and checks the open descriptor with `fstat` (regular file, size within `maxBytes`), then reads at most
    /// `maxBytes + 1` bytes from it, so a file that grew past the limit meanwhile is `tooLarge` too. `O_NOFOLLOW` covers only
    /// the last path component: a symlinked parent directory is still followed (the daemon builds `url` from the workspace
    /// root and a path git listed).
    static func readRegularFile(at url: URL, maxBytes: Int) -> RegularFileRead {
        var descriptor: Int32
        repeat {
            descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        } while descriptor < 0 && errno == EINTR
        guard descriptor >= 0 else { return errno == ELOOP ? .notRegular : .unreadable(errno) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .unreadable(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .notRegular }
        guard info.st_size <= maxBytes else { return .tooLarge }
        let limit = min(Int(info.st_size), maxBytes) + 1
        var bytes = [UInt8](repeating: 0, count: limit)
        var total = 0
        while total < limit {
            let count = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + total, limit - total) }
            if count < 0 {
                if errno == EINTR { continue }
                return .unreadable(errno)
            }
            if count == 0 { break }
            total += count
        }
        return total > maxBytes ? .tooLarge : .content(Data(bytes[..<total]))
    }

    private static func lineCount(_ data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        let newlines = data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        return data.last == 0x0A ? newlines : newlines + 1
    }

    /// A change token for one file: stable while the file is, different once its size, modification time or counts change.
    /// A tracked file's token includes the base it was measured against (#1153: a binary's counts are 0/0 whatever the base
    /// holds); an untracked file has none.
    private static func token(
        _ path: String, _ status: DiffFileStatus, _ additions: Int, _ deletions: Int, _ url: URL?, base: String?
    ) -> String {
        let attributes = url.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let size = attributes?[.size] as? Int ?? 0
        let text = "\(path)|\(status.rawValue)|\(additions)|\(deletions)|\(modified)|\(size)|\(base ?? "")"
        return SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: One file

    func file(_ entry: DiffFileSummary, workspace: URL, base: DiffBase) async throws -> (hunks: [DiffHunk], isBinary: Bool, tooLarge: Bool) {
        if entry.isBinary { return ([], true, false) }
        if entry.tooLarge { return ([], false, true) }
        if entry.status == .untracked { return try await BlockingIO.run { try untrackedHunks(entry, in: workspace) } }
        var paths = [entry.path]
        if let old = entry.oldPath { paths.insert(old, at: 0) }
        let text = try await read(
            ["diff", "-M", "-U3", "--no-color", "--no-ext-diff", "--no-textconv", base.revision] + (base.to.map { [$0] } ?? []) + ["--"] + paths,
            in: workspace
        )
        guard text.utf8.count <= maxFileBytes else { return ([], false, true) }
        let parsed = DiffParser.parse(text)
        return (parsed.hunks, parsed.isBinary, false)
    }

    /// An untracked file has no diff in git's eyes: its lines are all additions.
    private func untrackedHunks(_ entry: DiffFileSummary, in workspace: URL) throws -> (hunks: [DiffHunk], isBinary: Bool, tooLarge: Bool) {
        let url = workspace.appending(path: entry.path)
        let data: Data
        switch Self.readRegularFile(at: url, maxBytes: maxFileBytes) {
        case let .content(read): data = read
        case .tooLarge: return ([], false, true)
        case .notRegular: return ([], false, false)
        case let .unreadable(code): throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        if data.prefix(8000).contains(0) { return ([], true, false) }
        // Split on bytes: Character-wise "\r\n" is one Character and would collapse a CRLF file into one line.
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if lines.last == "" { lines.removeLast() }
        guard !lines.isEmpty else { return ([], false, false) }
        let rows = lines.enumerated().map { DiffHunkLine(kind: .added, oldNumber: nil, newNumber: $0.offset + 1, text: $0.element) }
        let hunk = DiffHunk(header: "@@ -0,0 +1,\(lines.count) @@", oldStart: 0, oldCount: 0, newStart: 1, newCount: lines.count, lines: rows)
        return ([hunk], false, false)
    }
}
