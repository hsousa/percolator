import Foundation

/// The addresses of trackers whose issues are named by a key (`ENG-123`) and have no repository (#1618): Linear and Jira.
/// Keys are upper case as the sites write them. What `WorkItem.key` holds is persisted (ADR 0066).
enum KeyedIssueAddress {
    static func linear(for url: URL) -> WorkItem? {
        guard let page = Page(url), page.isSecure, ["linear.app", "www.linear.app"].contains(page.host), page.port == nil,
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
        guard let page = Page(url), !["github.com", "linear.app"].contains(where: page.isWithin) else { return nil }
        guard page.isWithin("atlassian.net") else { return selfHostedJira(page) }
        guard page.isSecure, page.port == nil, page.host.split(separator: ".").count == 3 else { return nil }
        if page.path.count == 2, page.path[0] == "browse" { return jira(page, issue: page.path[1]) }
        return isCloudBoard(page.path) ? jira(page, issue: page.selectedIssue) : nil
    }

    /// `/browse/<KEY>` or `/secure/RapidBoard.jspa?selectedIssue=<KEY>`, at the root or below one context path segment.
    private static func selfHostedJira(_ page: Page) -> WorkItem? {
        guard (2...3).contains(page.path.count) else { return nil }
        let context = page.path.count == 3 ? page.path[0] : nil
        guard context.map({ $0.wholeMatch(of: /[A-Za-z0-9_-][A-Za-z0-9._-]{0,63}/) != nil }) ?? true else { return nil }
        return switch (page.path[page.path.count - 2], page.path[page.path.count - 1]) {
        case ("browse", let issue): jira(page, context: context, issue: issue)
        case ("secure", "RapidBoard.jspa"): jira(page, context: context, issue: page.selectedIssue)
        default: nil
        }
    }

    private static func jira(_ page: Page, context: String? = nil, issue: String?) -> WorkItem? {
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

    /// An http(s) address with a plain host name and no user.
    private struct Page {
        let isSecure: Bool
        let host: String
        /// Nil for the scheme's own port.
        let port: Int?
        let path: [String]
        /// The one `selectedIssue` of the query; nil for none or several.
        let selectedIssue: String?

        init?(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = url.host(percentEncoded: true)?.lowercased(), host.utf8.count <= 253,
                  host.wholeMatch(of: /[a-z0-9-]+(\.[a-z0-9-]+)*/) != nil, url.user() == nil, url.password() == nil else { return nil }
            isSecure = scheme == "https"
            self.host = host
            port = url.port == (isSecure ? 443 : 80) ? nil : url.port
            path = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let selected = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "selectedIssue" } ?? []
            selectedIssue = selected.count == 1 ? selected[0].value : nil
        }

        func isWithin(_ domain: String) -> Bool { host == domain || host.hasSuffix(".\(domain)") }
    }
}
