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

    public func isRepository(_ directory: URL) async -> Bool {
        let output = try? await git.run(["rev-parse", "--is-inside-work-tree"], in: directory)
        return output?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    public func repositoryRoot(_ directory: URL) async throws -> URL {
        let output = try await git.run(["rev-parse", "--show-toplevel"], in: directory)
        return URL(fileURLWithPath: output.trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
    }

    public func list(repository: URL) async throws -> [WorktreeInfo] {
        Self.parsePorcelain(try await git.run(["worktree", "list", "--porcelain"], in: repository))
    }

    public func add(repository: URL, path: URL, branch: String, baseRef: String) async throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await git.run(["worktree", "add", "-b", branch, path.path, baseRef], in: repository)
    }

    public func remove(repository: URL, path: URL, force: Bool) async throws {
        try await git.run(["worktree", "remove"] + (force ? ["--force"] : []) + [path.path], in: repository)
    }

    public func prune(repository: URL) async throws {
        try await git.run(["worktree", "prune"], in: repository)
    }

    /// `force == false` uses `-d`, which refuses to delete unmerged branches.
    public func deleteBranch(repository: URL, branch: String, force: Bool) async throws {
        try await git.run(["branch", force ? "-D" : "-d", branch], in: repository)
    }

    /// True when `branch` is fully merged into the repository's current HEAD.
    public func isBranchMerged(repository: URL, branch: String) async throws -> Bool {
        let output = try await git.run(["branch", "--list", "--merged", "HEAD", branch], in: repository)
        return !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func hasUncommittedChanges(_ worktree: URL) async throws -> Bool {
        !(try await git.run(["status", "--porcelain"], in: worktree)).isEmpty
    }

    static func parsePorcelain(_ text: String) -> [WorktreeInfo] {
        var result: [WorktreeInfo] = []
        var current: WorktreeInfo?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty {
                if let finished = current { result.append(finished) }
                current = nil
                continue
            }
            let parts = line.split(separator: " ", maxSplits: 1)
            let value = parts.count > 1 ? String(parts[1]) : nil
            switch parts[0] {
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
