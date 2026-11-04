import Foundation

/// How a remote host's tab reaches that host's `localhost` (#259): its loopback URLs are loaded from a local forward
/// (`http://localhost:<localPort>/…`) while the tab, the daemon and `BrowserSync` keep the original URL. Pure. `forwards`
/// maps remote port -> local port (the leases a tab holds).
public struct RemoteLoopbackRewrite: Equatable, Sendable {
    public var forwards: [UInt16: UInt16]

    public init(forwards: [UInt16: UInt16] = [:]) {
        self.forwards = forwards
    }

    public enum Navigation: Equatable, Sendable {
        /// Not the host's loopback: loaded as is.
        case direct
        /// Already a local forward URL (a leased local port).
        case alreadyForwarded
        /// A loopback URL of the host that needs a forward for `remotePort` first.
        case forward(remotePort: UInt16)
    }

    /// An http(s) URL whose authority is a genuine loopback one (`BrowserURL.loopbackHost`, judged on the host as
    /// written, never the decoded one), with the host spelling a rewritten URL carries.
    private struct Loopback {
        let parts: URLComponents
        let scheme: String
        let host: String

        init?(_ url: URL) {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let scheme = parts.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", let written = parts.percentEncodedHost,
                  let host = BrowserURL.loopbackHost(written) else { return nil }
            self.parts = parts
            self.scheme = scheme
            self.host = host
        }

        var defaultPort: Int { scheme == "https" ? 443 : 80 }
        /// The port named, default implied; nil outside 1...65535.
        var port: UInt16? { UInt16(exactly: parts.port ?? defaultPort).flatMap { $0 == 0 ? nil : $0 } }
    }

    /// The port an http(s) loopback URL names on the host (default ports implied); nil for anything else or port 0.
    public static func remotePort(of url: URL) -> UInt16? {
        Loopback(url)?.port
    }

    /// `url` loaded through its forward, or nil when it isn't a loopback URL or has no forward yet. The host is the
    /// validated spelling (localhost names keep theirs, lowercased: vhosts; every numeric loopback becomes `127.0.0.1`).
    public func forwarded(_ url: URL) -> URL? {
        guard let loopback = Loopback(url), let remote = loopback.port, let local = forwards[remote] else { return nil }
        return Self.replacingAuthority(of: url, loopback, port: Int(local) == loopback.defaultPort ? nil : Int(local))
    }

    /// The original URL of a forward URL, or nil when `url` isn't one (not loopback, or its port isn't a leased local port).
    /// Numeric loopback hosts come back `127.0.0.1`, names lowercased.
    public func original(_ url: URL) -> URL? {
        guard let loopback = Loopback(url), let local = loopback.port, let remote = remote(forLocal: local) else { return nil }
        return Self.replacingAuthority(of: url, loopback, port: Int(remote) == loopback.defaultPort ? nil : Int(remote))
    }

    /// The remote port a leased local port stands for. A same-port entry (`forwards[p] == p`) wins over any other entry
    /// holding `p` as its local port (a random fallback port can equal another remote's same-port one): that port is
    /// the host's own `p`, never remapped. Else the first entry with that local port.
    private func remote(forLocal local: UInt16) -> UInt16? {
        if forwards[local] == local { return local }
        return forwards.first(where: { $0.value == local })?.key
    }

    /// `url` with its host set to the validated one and its port replaced (nil drops it), as a text edit of
    /// `absoluteString` (Foundation's parse already turns a stray `%` into `%25`, so `URLComponents` setters give the same
    /// text on macOS 27; the edit keeps every other byte by construction). The result is parsed back and must carry
    /// exactly `loopback.host`, `port` and the input's other parts, else nil (defence in depth: the text edit and
    /// Foundation's parser disagreeing about where the authority is; no input found that does).
    private static func replacingAuthority(of url: URL, _ loopback: Loopback, port: Int?) -> URL? {
        let text = url.absoluteString
        guard let schemeEnd = text.range(of: "://") else { return nil }
        let authorityStart = schemeEnd.upperBound
        let authorityEnd = text[authorityStart...].firstIndex { "/?#".contains($0) } ?? text.endIndex
        let authority = text[authorityStart..<authorityEnd]
        let userinfoEnd = authority.lastIndex(of: "@").map { authority.index(after: $0) } ?? authority.startIndex
        let portText = port.map { ":\($0)" } ?? ""
        let rebuilt = text[..<authorityStart] + authority[..<userinfoEnd] + loopback.host + portText + text[authorityEnd...]
        let input = loopback.parts
        guard let result = URL(string: rebuilt), let check = URLComponents(url: result, resolvingAgainstBaseURL: false),
              check.percentEncodedHost == loopback.host, check.port == port, check.scheme == input.scheme,
              check.percentEncodedUser == input.percentEncodedUser, check.percentEncodedPassword == input.percentEncodedPassword,
              check.percentEncodedPath == input.percentEncodedPath, check.percentEncodedQuery == input.percentEncodedQuery,
              check.percentEncodedFragment == input.percentEncodedFragment else { return nil }
        return result
    }

    /// `text` mapped back when it is a forward URL; anything else (unknown ports, other hosts, garbage) verbatim.
    public func original(_ text: String) -> String {
        URL(string: text).flatMap { original($0) }?.absoluteString ?? text
    }

    public func classify(_ url: URL) -> Navigation {
        guard let loopback = Loopback(url), let remote = loopback.port else { return .direct }
        // The port as the browser connects (default implied): a same-port entry (`forwards[p] == p`) is among the values.
        if forwards.values.contains(remote) { return .alreadyForwarded }
        return .forward(remotePort: remote)
    }
}
