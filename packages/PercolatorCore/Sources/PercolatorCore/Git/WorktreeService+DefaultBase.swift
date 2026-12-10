import Foundation

/// The base of a new worktree nobody named one for (#1342): the default branch as the remote has it, unless the local
/// one holds commits the remote doesn't. Neither call moves a local branch or touches the main checkout.
extension WorktreeService {
    static let fetchTimeout: Duration = .seconds(5)

    /// Where the default branch is: a local branch, or (without one) the remote-tracking `origin/<name>`.
    private enum DefaultHead {
        case local(String)
        case remote(String)
    }

    /// The remote's default (`origin/HEAD`) wins over a local `main`/`master` that may be a leftover.
    private func defaultHead(repository: URL) async -> DefaultHead? {
        let prefix = "refs/remotes/origin/"
        if let output = try? await read(["rev-parse", "--symbolic-full-name", "--verify", "--quiet", "\(prefix)HEAD"], in: repository) {
            let ref = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if ref.hasPrefix(prefix) {
                let name = String(ref.dropFirst(prefix.count))
                return (try? await branchExists(repository: repository, branch: name)) == true ? .local(name) : .remote(name)
            }
        }
        // No `origin/HEAD` here, so this can only answer a local branch.
        return await defaultBranch(repository: repository).map { .local($0) }
    }

    /// The base from the refs as they are (never fetches): the local default branch's upstream when the local branch
    /// is level with or behind it, else the local branch. Nil without a default branch.
    func defaultBase(repository: URL) async -> String? {
        switch await defaultHead(repository: repository) {
        case nil:
            return nil
        case let .remote(name):
            return "origin/\(name)"
        case let .local(name):
            let prefix = "refs/remotes/"
            guard let output = try? await read(
                ["rev-parse", "--symbolic-full-name", "--verify", "--quiet", "--end-of-options", "\(name)@{upstream}"], in: repository
            ) else { return name }
            let upstream = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard upstream.hasPrefix(prefix),
                  (try? await isAncestor("refs/heads/\(name)", of: upstream, repository: repository)) == true else { return name }
            return String(upstream.dropFirst(prefix.count))
        }
    }

    /// Fetches the default branch's upstream. Best effort: offline, a credential question or a slow remote leaves the
    /// refs as they were. No tags, no `FETCH_HEAD` (the person's).
    func fetchDefaultBase(repository: URL) async {
        let remote: String
        let ref: String
        switch await defaultHead(repository: repository) {
        case nil:
            return
        case let .remote(name):
            (remote, ref) = ("origin", "refs/heads/\(name)")
        case let .local(name):
            guard let configuredRemote = await configValue("branch.\(name).remote", repository: repository),
                  let merge = await configValue("branch.\(name).merge", repository: repository) else { return }
            (remote, ref) = (configuredRemote, merge)
        }
        // `.` is an upstream that is another local branch: nothing to fetch.
        guard remote != "." else { return }
        _ = try? await git.run(
            [
                "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--no-write-fetch-head", "--no-auto-gc",
                "--end-of-options", remote, ref,
            ],
            in: repository, timeout: Self.fetchTimeout, environment: Git.unattended
        )
    }

    private func configValue(_ key: String, repository: URL) async -> String? {
        let value = try? await read(["config", "--get", key], in: repository).trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
}
