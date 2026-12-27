import Foundation

/// The addresses of GitLab and Forejo (and Gitea) issues, on any host (#1619). The key names the host without its port,
/// as `RemoteKey` does: a repository's ssh remote doesn't say which port its pages use. What `WorkItem.key` holds is
/// persisted (ADR 0066).
enum ForgeIssueAddress {
    private static let gitlabHost = "gitlab.com"
    private static let forejoHost = "codeberg.org"
    /// Sites known to be neither, whatever their paths look like or a remote says.
    private static let otherHosts = [RemoteKey.defaultHost, "bitbucket.org", "dev.azure.com", "visualstudio.com", "atlassian.net", "linear.app"]
    /// First path segments that are site sections, not accounts: a group's own items name no repository.
    private static let reservedByGitLab: Set<String> = ["admin", "api", "assets", "dashboard", "explore", "groups", "users"]
    private static let reservedByForejo: Set<String> = ["admin", "api", "assets", "explore", "org", "user"]

    /// `/<group>/…/<project>/-/issues/<n>` or `/-/work_items/<n>`, and what is below them.
    static func gitlab(for url: URL) -> WorkItem? {
        guard let page = IssuePage(url), page.host != forejoHost, let dash = page.path.firstIndex(of: "-"), page.path.count >= dash + 3,
              ["issues", "work_items"].contains(page.path[dash + 1]) else { return nil }
        return item(.gitlab, page, repository: page.path[..<dash], number: page.path[dash + 2])
    }

    /// `/<owner>/<repo>/issues/<n>`. Other sites use the same shape: see `isKnownForejo` and `isHostOfARemote`.
    static func forejo(for url: URL) -> WorkItem? {
        guard let page = IssuePage(url), page.host != gitlabHost, page.path.count == 4, page.path[2] == "issues" else { return nil }
        return item(.forejo, page, repository: page.path[..<2], number: page.path[3])
    }

    static func isKnownForejo(_ item: WorkItem) -> Bool { host(of: item) == forejoHost }

    static func isHostOfARemote(_ item: WorkItem, in projects: [Project]) -> Bool {
        guard let host = host(of: item) else { return false }
        return projects.contains { $0.remotes?.contains { $0.key?.host == host } == true }
    }

    /// Issue `number` of the repository `remote` names. Which of the two its host runs is a guess where the address
    /// doesn't tell: it changes the item's address, never what it equals (`WorkItem.identity`). An ssh remote says no web
    /// port, and an alias of `~/.ssh/config` (no dot) no site.
    static func item(remote: GitRemote, number: String) -> WorkItem? {
        guard let key = remote.key, GitHubAddress.number(number) != nil, !isElsewhere(key) else { return nil }
        var site = "https://\(key.host)"
        if let web = URL(string: remote.url), let scheme = web.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            if key.host != gitlabHost, key.host != forejoHost { site = "\(scheme)://\(key.host)\(web.port.map { ":\($0)" } ?? "")" }
        } else if !key.host.contains(".") {
            return nil
        }
        let isGitLab = key.host == gitlabHost || key.host.hasPrefix("gitlab.") || key.path.split(separator: "/").count > 2
        return WorkItemRecognizer.item(
            for: "\(site)/\(key.path)/\(isGitLab ? "-/" : "")issues/\(number)", as: isGitLab ? .gitlab : .forejo)
    }

    /// A remote that is plainly no GitLab's or Forejo's: an ssh alias made of a known host (`github.com-work`), AWS
    /// CodeCommit, or the path of Azure DevOps (`_git`), Bitbucket Server (`scm`) or a folder of a plain ssh server.
    private static func isElsewhere(_ key: RemoteKey) -> Bool {
        let path = key.path.split(separator: "/")
        return (otherHosts + [gitlabHost, forejoHost]).contains { key.host.hasPrefix("\($0)-") } || key.host.hasPrefix("git-codecommit.")
            || path.contains("_git") || path.first.map { ["scm", "srv", "home", "var", "opt", "mnt"].contains($0) } == true
    }

    private static func item(_ tracker: WorkItemTracker, _ page: IssuePage, repository path: ArraySlice<String>, number: String) -> WorkItem? {
        guard !otherHosts.contains(where: page.isWithin), ![gitlabHost, forejoHost].contains(page.host) || (page.isSecure && page.port == nil),
              let owner = path.first, !(tracker == .gitlab ? reservedByGitLab : reservedByForejo).contains(owner.lowercased()), path.allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil }),
              let number = GitHubAddress.number(number) else { return nil }
        let repository = path.joined(separator: "/")
        guard let remote = RemoteKey(host: page.host, path: repository) else { return nil }
        let key = "\(remote)#\(number)"
        guard key.utf8.count <= WorkItem.maxFieldLength else { return nil }
        let site = "\(page.isSecure ? "https" : "http")://\(page.host)\(page.port.map { ":\($0)" } ?? "")"
        return WorkItem(
            tracker: tracker, key: key, reference: "#\(number)", repository: repository,
            url: "\(site)/\(repository)/\(tracker == .gitlab ? "-/" : "")issues/\(number)"
        )
    }

    private static func host(of item: WorkItem) -> String? { URL(string: item.url)?.host() }
}
