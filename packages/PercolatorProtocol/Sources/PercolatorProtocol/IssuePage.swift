import Foundation

/// An http(s) address with a plain host name and no user.
struct IssuePage {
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
