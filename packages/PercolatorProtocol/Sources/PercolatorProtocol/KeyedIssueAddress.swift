import Foundation

/// The addresses of trackers whose issues are named by a key (`ENG-123`) and have no repository (#1618): Linear and Jira.
/// Keys are upper case as the sites write them. What `WorkItem.key` holds is persisted (ADR 0066).
enum KeyedIssueAddress {
    static func linear(for url: URL) -> WorkItem? {
        guard let page = IssuePage(url), page.isSecure, ["linear.app", "www.linear.app"].contains(page.host), page.port == nil,
              (3...4).contains(page.path.count), page.path[1] == "issue", page.path[0].wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,99}/) != nil,
              page.path[2].wholeMatch(of: /[A-Z][A-Z0-9]{0,9}-[1-9][0-9]{0,9}/) != nil else { return nil }
        let workspace = page.path[0], issue = page.path[2]
        return WorkItem(
            tracker: .linear, key: "\(workspace)/\(issue)".lowercased(), reference: issue, repository: nil,
            url: "https://linear.app/\(workspace)/issue/\(issue)"
        )
    }

    /// Jira Cloud on `*.atlassian.net`; any other host is taken for a self-hosted one, also on http.
    static func jira(for url: URL) -> WorkItem? {
        guard let page = IssuePage(url), !["github.com", "linear.app"].contains(where: page.isWithin) else { return nil }
        guard page.isWithin("atlassian.net") else { return selfHostedJira(page) }
        guard page.isSecure, page.port == nil, page.host.split(separator: ".").count == 3 else { return nil }
        if page.path.count == 2, page.path[0] == "browse" { return jira(page, issue: page.path[1]) }
        return isCloudBoard(page.path) ? jira(page, issue: page.selectedIssue) : nil
    }

    /// `/browse/<KEY>` or `/secure/RapidBoard.jspa?selectedIssue=<KEY>`, at the root or below one context path segment.
    private static func selfHostedJira(_ page: IssuePage) -> WorkItem? {
        guard (2...3).contains(page.path.count) else { return nil }
        let context = page.path.count == 3 ? page.path[0] : nil
        guard context.map({ $0.wholeMatch(of: /[A-Za-z0-9_-][A-Za-z0-9._-]{0,63}/) != nil }) ?? true else { return nil }
        return switch (page.path[page.path.count - 2], page.path[page.path.count - 1]) {
        case ("browse", let issue): jira(page, context: context, issue: issue)
        case ("secure", "RapidBoard.jspa"): jira(page, context: context, issue: page.selectedIssue)
        default: nil
        }
    }

    private static func jira(_ page: IssuePage, context: String? = nil, issue: String?) -> WorkItem? {
        guard let issue, issue.wholeMatch(of: /[A-Z][A-Z0-9_]{1,63}-[1-9][0-9]{0,9}/) != nil else { return nil }
        let site = page.host + (page.port.map { ":\($0)" } ?? "") + (context.map { "/\($0)" } ?? "")
        return WorkItem(
            tracker: .jira, key: "\(site)/\(issue)".lowercased(), reference: issue, repository: nil,
            url: "\(page.isSecure ? "https" : "http")://\(site)/browse/\(issue)"
        )
    }

    /// `/jira/software/[c/]projects/<KEY>/boards/<n>[/backlog]`.
    private static func isCloudBoard(_ path: [String]) -> Bool {
        guard path.starts(with: ["jira", "software"]) else { return false }
        var rest = path.dropFirst(2)
        if rest.first == "c" { rest = rest.dropFirst() }
        if rest.count == 5, rest.last == "backlog" { rest = rest.dropLast() }
        let parts = Array(rest)
        return parts.count == 4 && parts[0] == "projects" && parts[1].wholeMatch(of: /[A-Z][A-Z0-9_]{1,63}/) != nil
            && parts[2] == "boards" && parts[3].wholeMatch(of: /[0-9]{1,10}/) != nil
    }
}
