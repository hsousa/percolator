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

    /// What the address field opens (#931): a web address, or a local file path the daemon resolves (ADR 0022).
    public enum Address: Hashable, Sendable {
        case web(URL)
        /// As typed (trimmed): absolute or `~/` (the host's home). The daemon checks it and builds the `file://` URL.
        case file(String)
    }

    /// Trimmed text starting `/` or `~/` is a local file path (spaces kept, never a search); a `file:///` URL (a file tab's
    /// own, as the field shows it) is its decoded path; anything else is `normalize`'s.
    public static func address(_ input: String) -> Address? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/") || text.hasPrefix("~/") { return .file(text) }
        if text.lowercased().hasPrefix("file://") {
            guard let url = URL(string: text), url.host()?.isEmpty ?? true else { return nil }
            let path = url.path(percentEncoded: false)
            return path.hasPrefix("/") ? .file(path) : nil
        }
        return normalize(text).map(Address.web)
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

    /// `localhost`, `*.localhost`, `127.0.0.0/8`, `::1` (the `loopbackHost` rule).
    public static func isLoopback(_ url: String) -> Bool {
        guard let raw = URL(string: url)?.host(percentEncoded: true) else { return false }
        return loopbackHost(raw) != nil
    }

    /// The ONE loopback-host rule (#259: a remote tab's rewrite trusts it to name only this machine). `encoded` is the
    /// host as written (`URLComponents.percentEncodedHost` or `URL.host(percentEncoded: true)`), never the decoded one: any
    /// `%` is refused (`evil.com%2F.localhost` decodes to `evil.com/.localhost`). Accepted, case-insensitive, one trailing
    /// dot allowed: `localhost`, `<labels>.localhost` (labels `[a-z0-9-]+`, none empty), a dotted-decimal IPv4 in 127/8
    /// (4 parts, no leading zeros: `0x7f.1`, `2130706433`, `127.0.0.01` are not), `::1`/`[::1]`. Returns the spelling a
    /// rewritten URL may carry: names lowercased (trailing dot kept), every numeric form `127.0.0.1`; nil otherwise.
    static func loopbackHost(_ encoded: String) -> String? {
        guard !encoded.contains("%") else { return nil }
        let lowered = encoded.lowercased()
        if lowered == "::1" || lowered == "[::1]" { return "127.0.0.1" }
        let host = lowered.hasSuffix(".") ? String(lowered.dropLast()) : lowered
        if isLoopbackIPv4(host) { return "127.0.0.1" }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let isLabel = { (label: Substring) in
            !label.isEmpty && label.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        }
        guard labels.last == "localhost", labels.allSatisfy(isLabel) else { return nil }
        return lowered
    }

    private static func isLoopbackIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { part -> Int? in
            guard (1...3).contains(part.count), part.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }),
                  part == "0" || !part.hasPrefix("0") else { return nil }
            return Int(part).flatMap { $0 <= 255 ? $0 : nil }
        }
        return parts.count == 4 && octets.count == 4 && octets[0] == 127
    }

    /// An http or https URL (what a browser tab stores).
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
