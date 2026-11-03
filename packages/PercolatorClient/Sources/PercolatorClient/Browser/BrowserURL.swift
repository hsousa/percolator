import Darwin
import Foundation

/// What the browser's address field makes of typed text, and how a page's URL is named (#255). Pure.
public enum BrowserURL {
    public static let searchEndpoint = "https://duckduckgo.com/"

    /// A typed scheme is kept (http and https only: anything else is nil). Without one: `localhost`, `*.localhost`, an IP
    /// address or `*.local` gets `http://`; text with a dot and no spaces gets `https://`; anything else is a search.
    public static func normalize(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let separator = text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) {
            let scheme = text[..<separator.upperBound].dropLast(3).lowercased()
            guard scheme == "http" || scheme == "https", let url = URL(string: text), url.host()?.isEmpty == false else { return nil }
            return url
        }
        guard !text.contains(where: \.isWhitespace) else { return search(text) }
        let authority = String(text.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        let host = hostName(ofAuthority: authority)
        if isLocal(host) { return URL(string: "http://" + text) ?? search(text) }
        if host.contains(".") { return URL(string: "https://" + text) ?? search(text) }
        return search(text)
    }

    /// `host:port` (or just the host) of a URL, for tab titles and messages; IPv6 hosts in brackets.
    public static func hostAndPort(_ url: String) -> String? {
        guard let parsed = URL(string: url), let raw = parsed.host(), !raw.isEmpty else { return nil }
        let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let shown = host.contains(":") ? "[\(host)]" : host
        return parsed.port.map { "\(shown):\($0)" } ?? shown
    }

    /// The URL without its http(s) scheme and trailing slash, for lists.
    public static func display(_ url: String) -> String {
        var text = url
        for scheme in ["https://", "http://"] where text.lowercased().hasPrefix(scheme) {
            text = String(text.dropFirst(scheme.count))
            break
        }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// `localhost`, `*.localhost`, `127.0.0.0/8`, `::1`.
    public static func isLoopback(_ url: String) -> Bool {
        guard let raw = URL(string: url)?.host() else { return false }
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        var address = in_addr()
        return inet_pton(AF_INET, host, &address) == 1 && UInt32(bigEndian: address.s_addr) >> 24 == 127
    }

    /// An http or https URL (what a browser tab stores and recents keep).
    public static func isWeb(_ url: String) -> Bool {
        let lowered = url.lowercased()
        return lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
    }

    static func hostName(ofAuthority authority: String) -> String {
        let hostPort = authority.split(separator: "@", omittingEmptySubsequences: false).last.map(String.init) ?? authority
        if hostPort.hasPrefix("["), let end = hostPort.firstIndex(of: "]") {
            return String(hostPort[hostPort.index(after: hostPort.startIndex)..<end]).lowercased()
        }
        return String(hostPort.prefix { $0 != ":" }).lowercased()
    }

    static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }

    static func search(_ text: String) -> URL? {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&=?#"))
        guard let query = text.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: searchEndpoint + "?q=" + query)
    }
}
