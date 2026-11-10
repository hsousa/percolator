import Foundation

extension BrowserURL {
    /// The same page: scheme, host (case-insensitive, IPv6 brackets ignored), port (80/443 implied), path (empty is `/`),
    /// query and fragment match. The browser host commits `http://host` as `http://host/`; that is neither a redirect nor another
    /// tab URL. Anything that isn't http(s) with a host compares as text.
    static func isSamePage(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard let left = PageKey(lhs), let right = PageKey(rhs) else { return false }
        return left == right
    }

    private struct PageKey: Equatable {
        let scheme: String
        let host: String
        let port: Int
        let path: String
        let query: String?
        let fragment: String?

        init?(_ text: String) {
            guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty else { return nil }
            self.scheme = scheme
            self.host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            port = parts.port ?? (scheme == "https" ? 443 : 80)
            path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
            query = parts.percentEncodedQuery
            fragment = parts.percentEncodedFragment
        }
    }
}
