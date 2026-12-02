import Foundation
import PercolatorProtocol

/// The commits since a session's base and one commit's own diff (#1154).
extension DiffComputer {
    /// The commits on `HEAD` since `base`, newest first, at most `DiffCommit.maxListed` (`truncated`: there were more).
    /// None when `base` is `HEAD` or the empty tree. Never throws: a git failure lists nothing.
    func commits(since base: DiffBase, workspace: URL) async -> (commits: [DiffCommit], truncated: Bool) {
        guard base.to == nil, base.label != "HEAD", base.revision != Self.emptyTree, DiffCommit.isValidSHA(base.revision) else {
            return ([], false)
        }
        // A commit id never reads as an option; `--` ends the revisions. Unit/record separators can't be in a subject line.
        guard let output = try? await read(
            ["log", "--no-color", "-n", "\(DiffCommit.maxListed + 1)", "--format=%H%x1f%s%x1e", "\(base.revision)..HEAD", "--"],
            in: workspace
        ) else { return ([], false) }
        let commits = output.split(separator: "\u{1e}").compactMap { record -> DiffCommit? in
            let fields = record.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\u{1f}", maxSplits: 1, omittingEmptySubsequences: false)
            guard let sha = fields.first.map(String.init), DiffCommit.isValidSHA(sha) else { return nil }
            return DiffCommit(sha: sha, subject: DeviceName.cleaned(fields.count > 1 ? String(fields[1]) : ""))
        }
        return (Array(commits.prefix(DiffCommit.maxListed)), commits.count > DiffCommit.maxListed)
    }

    /// `sha`'s own diff: from its first parent (the empty tree for a root commit) to it. `sha` must be a full commit id
    /// (`DiffCommit.isValidSHA`); one git doesn't know throws.
    func commitBase(_ sha: String, workspace: URL) async throws -> DiffBase {
        guard DiffCommit.isValidSHA(sha) else { throw ProtocolError(code: .invalidRequest, message: "Not a commit id: \(sha)") }
        _ = try await read(["rev-parse", "--verify", "--quiet", "\(sha)^{commit}"], in: workspace)
        guard let output = try? await read(["rev-parse", "--verify", "--quiet", "\(sha)^1"], in: workspace) else {
            return DiffBase(revision: Self.emptyTree, label: "empty", to: sha)
        }
        let parent = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DiffCommit.isValidSHA(parent) else { return DiffBase(revision: Self.emptyTree, label: "empty", to: sha) }
        return DiffBase(revision: parent, label: String(parent.prefix(7)), to: sha)
    }
}
