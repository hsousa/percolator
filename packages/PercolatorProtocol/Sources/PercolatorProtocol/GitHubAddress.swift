import Foundation

/// THE rules for what a github.com address may name (#228, #1616): the pieces become `gh` arguments, so everything is
/// validated here, for link previews and work items alike.
public enum GitHubAddress {
    /// A repository whose parts GitHub allows; `name` without a trailing `.git`.
    public struct Repository: Hashable, Sendable {
        public let owner: String
        public let name: String

        public init?(owner: String, name: String) {
            var name = name
            if name.hasSuffix(".git") { name.removeLast(4) } // `.git` alone leaves "" and fails the regex below
            // `_` and a short code end the name of an account its company manages (`jane_acme`).
            guard !GitHubAddress.reservedOwners.contains(owner.lowercased()), owner.utf8.count <= 39,
                  owner.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*(_[A-Za-z0-9]+)?/) != nil,
                  name.wholeMatch(of: /[A-Za-z0-9._-]{1,100}/) != nil, name != ".", name != ".." else { return nil }
            self.owner = owner
            self.name = name
        }
    }

    /// First path segments that are site sections, not accounts (`/orgs/x` is an organisation page, not a repo).
    private static let reservedOwners: Set<String> = [
        "orgs", "users", "settings", "marketplace", "topics", "sponsors", "features", "apps", "notifications", "login",
        "explore", "collections", "trending", "search", "pulls", "issues", "codespaces", "organizations", "enterprise", "about",
    ]

    /// The path segments of an https github.com page; nil for any other host, port or scheme, a user in the address, or
    /// an escaped path.
    public static func segments(of url: URL) -> [String]? {
        guard url.scheme?.lowercased() == "https", let host = url.host(percentEncoded: true)?.lowercased(),
              host == "github.com" || host == "www.github.com", url.port == nil || url.port == 443,
              url.user() == nil, url.password() == nil else { return nil }
        let segments = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return segments.contains { $0.contains("%") } ? nil : segments
    }

    /// An issue or pull request number: no sign, no leading zero, at most 10 digits.
    public static func number(_ text: String) -> Int? {
        text.wholeMatch(of: /[1-9][0-9]{0,9}/) != nil ? Int(text) : nil
    }

    /// The issue open in a Project's side panel:
    /// `/users|orgs/<x>/projects/<n>[/views/<n>]?pane=issue&…&issue=owner|repo|number`, the `|` escaped or not.
    public static func projectPanelIssue(of url: URL) -> (repository: Repository, number: Int)? {
        guard let path = segments(of: url), path.count == 4 || path.count == 6, path[0] == "orgs" || path[0] == "users",
              path[2] == "projects", number(path[3]) != nil, path.count == 4 || (path[4] == "views" && number(path[5]) != nil),
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.contains(where: { $0.name == "pane" && $0.value == "issue" }) else { return nil }
        let named = query.filter { $0.name == "issue" }
        guard named.count == 1, var value = named[0].value else { return nil }
        // Escaped twice: `URL` escapes a whole query again when any part of it needs escaping (`?filterQuery=a|b&issue=o%7Cr%7C1`).
        if !value.contains("|") { value = value.removingPercentEncoding ?? value }
        let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let repository = Repository(owner: parts[0], name: parts[1]), let number = number(parts[2]) else { return nil }
        return (repository, number)
    }
}
