import CryptoKit
import Foundation
import PercolatorProtocol

/// What a diff is measured against: a revision git understands and a short label for the person.
struct DiffBase: Equatable, Sendable {
    let revision: String
    let label: String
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
    static let readOnly = ["--no-optional-locks", "-c", "diff.autoRefreshIndex=false"]

    /// Runs read-only git (`readOnly` first) in `workspace`.
    func read(_ arguments: [String], in workspace: URL) async throws -> String {
        try await git.run(Self.readOnly + arguments, in: workspace)
    }

    // MARK: Base

    /// A worktree session compares against the merge-base of `HEAD` and `baseRef` (so its committed work shows as well as
    /// its uncommitted work); a root session against `HEAD`. Never throws: anything unresolvable falls back to `HEAD`,
    /// and a repository without commits to the empty tree.
    func base(workspace: URL, isWorktree: Bool, baseRef: String) async -> DiffBase {
        guard (try? await read(["rev-parse", "--verify", "--quiet", "HEAD"], in: workspace)) != nil else {
            return DiffBase(revision: Self.emptyTree, label: "empty")
        }
        let head = DiffBase(revision: "HEAD", label: "HEAD")
        // baseRef comes from config and branch names: never let it be read as an option.
        guard isWorktree, !baseRef.isEmpty, !baseRef.hasPrefix("-"),
              let output = try? await read(["merge-base", "HEAD", baseRef], in: workspace) else { return head }
        let id = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.allSatisfy(\.isHexDigit) else { return head }
        return DiffBase(revision: id, label: String(id.prefix(7)))
    }

    // MARK: Summary

    func summary(workspace: URL, base: DiffBase) async throws -> (files: [DiffFileSummary], truncated: Bool) {
        let common = ["diff", "-z", "-M", "--no-color", "--no-ext-diff", "--no-textconv"]
        async let numstat = read(common + ["--numstat", base.revision, "--"], in: workspace)
        async let nameStatus = read(common + ["--name-status", base.revision, "--"], in: workspace)
        async let untracked = read(["ls-files", "--others", "--exclude-standard", "-z"], in: workspace)
        let (counts, statuses, others) = try await (numstat, nameStatus, untracked)

        let statusByPath = Dictionary(
            DiffParser.parseNameStatus(statuses).map { ($0.path, $0.status) }, uniquingKeysWith: { first, _ in first }
        )
        let files: [DiffFileSummary] = DiffParser.parseNumstat(counts).map { entry in
            let status = statusByPath[entry.path] ?? .modified
            return DiffFileSummary(
                path: entry.path, oldPath: entry.oldPath, status: status, additions: entry.additions, deletions: entry.deletions,
                isBinary: entry.isBinary, tooLarge: entry.additions + entry.deletions > maxFileBytes / 40,
                hash: Self.token(entry.path, status, entry.additions, entry.deletions, workspace.appending(path: entry.path))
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
        // attributesOfItem is lstat: a symlink reports itself, never its target, and only regular files are ever read.
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let isRegular = attributes?[.type] as? FileAttributeType == .typeRegular
        let size = attributes?[.size] as? Int ?? 0
        let tooLarge = isRegular && size > maxFileBytes
        var additions = 0
        var isBinary = false
        if isRegular, !tooLarge, let data = try? Data(contentsOf: url) {
            isBinary = data.prefix(8000).contains(0)
            if !isBinary { additions = Self.lineCount(data) }
        }
        return DiffFileSummary(
            path: path, status: .untracked, additions: additions, deletions: 0, isBinary: isBinary, tooLarge: tooLarge,
            hash: Self.token(path, .untracked, additions, 0, url)
        )
    }

    private static func lineCount(_ data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        let newlines = data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        return data.last == 0x0A ? newlines : newlines + 1
    }

    /// A change token for one file: stable while the file is, different once its size, modification time or counts change.
    private static func token(_ path: String, _ status: DiffFileStatus, _ additions: Int, _ deletions: Int, _ url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let size = attributes?[.size] as? Int ?? 0
        let text = "\(path)|\(status.rawValue)|\(additions)|\(deletions)|\(modified)|\(size)"
        return SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: One file

    func file(_ entry: DiffFileSummary, workspace: URL, base: DiffBase) async throws -> (hunks: [DiffHunk], isBinary: Bool, tooLarge: Bool) {
        if entry.isBinary { return ([], true, false) }
        if entry.tooLarge { return ([], false, true) }
        if entry.status == .untracked { return try untrackedHunks(entry, in: workspace) }
        var paths = [entry.path]
        if let old = entry.oldPath { paths.insert(old, at: 0) }
        let text = try await read(
            ["diff", "-M", "-U3", "--no-color", "--no-ext-diff", "--no-textconv", base.revision, "--"] + paths, in: workspace
        )
        guard text.utf8.count <= maxFileBytes else { return ([], false, true) }
        let parsed = DiffParser.parse(text)
        return (parsed.hunks, parsed.isBinary, false)
    }

    /// An untracked file has no diff in git's eyes: its lines are all additions.
    private func untrackedHunks(_ entry: DiffFileSummary, in workspace: URL) throws -> (hunks: [DiffHunk], isBinary: Bool, tooLarge: Bool) {
        let url = workspace.appending(path: entry.path)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { return ([], false, false) }
        guard (attributes[.size] as? Int ?? 0) <= maxFileBytes else { return ([], false, true) }
        let data = try Data(contentsOf: url)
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
