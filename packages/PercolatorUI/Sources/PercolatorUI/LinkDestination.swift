import Foundation

/// What a link shows before it opens (#535, ADR 0007): terminal OSC 8 and transcript links name their destination in a
/// tooltip. Printable ASCII only (Foundation gives hosts as punycode and percent-encodes the rest; anything left is
/// escaped here), so a lookalike host, a fraction slash or a bidi override can't pass for another destination. Past
/// `maxLength` the host stays in view: a userinfo shows as `…@`, a host keeps its end, the rest loses its middle.
public enum LinkDestination {
    public static let maxLength = 300
    static let maxHostLength = 120
    static let maxSchemeLength = 32

    public static func text(for url: URL) -> String {
        let full = escaped(url.absoluteString)
        guard full.count > maxLength else { return full }
        // No authority (`mailto:`, `data:`, a custom scheme): the start is what names it.
        guard let scheme = url.scheme, let rawHost = url.host(percentEncoded: false),
              full.lowercased().hasPrefix(escaped(scheme).lowercased() + "://")
        else { return elided(full, to: maxLength) }
        var authority = elided(escaped(scheme), to: maxSchemeLength) + "://"
        if url.user(percentEncoded: true) != nil || url.password(percentEncoded: true) != nil { authority += "…@" }
        var host = shownHost(rawHost)
        if host.count > maxHostLength { host = "…" + host.suffix(maxHostLength - 1) }
        authority += host
        if let port = url.port { authority += ":\(port)" }
        var rest = escaped(url.path(percentEncoded: true))
        if let query = url.query(percentEncoded: true) { rest += "?" + escaped(query) }
        if let fragment = url.fragment(percentEncoded: true) { rest += "#" + escaped(fragment) }
        return authority + elided(rest, to: maxLength - authority.count)
    }

    /// `text` within `limit` characters: its start (two thirds) and end around a `…`.
    private static func elided(_ text: String, to limit: Int) -> String {
        guard text.count > limit, limit > 1 else { return text.count > limit ? "…" : text }
        let head = (limit - 1) * 2 / 3
        return text.prefix(head) + "…" + text.suffix(limit - 1 - head)
    }

    /// The host as Foundation decoded it (IDN as punycode), with every delimiter a decoded `%2F`/`%40`/… could fake
    /// escaped again; an IPv6 literal in brackets.
    private static func shownHost(_ host: String) -> String {
        if !host.isEmpty, host.contains(":"), host.unicodeScalars.allSatisfy({ ipv6.contains($0) }) { return "[\(host)]" }
        return host.addingPercentEncoding(withAllowedCharacters: hostAllowed) ?? host
    }

    private static let ipv6 = CharacterSet(charactersIn: "0123456789abcdefABCDEF:.")
    private static let hostAllowed = printableASCII.subtracting(CharacterSet(charactersIn: "/?#@%:[]\\"))

    /// A transcript link's tooltip: a file link (`percolator-file:`, #477) its workspace path, any other its destination.
    static func text(forTranscriptLink url: URL) -> String {
        if url.scheme?.lowercased() == TranscriptFileLinks.scheme, let path = TranscriptFileLinks.path(ofLink: url) {
            return escaped(path)
        }
        return text(for: url)
    }

    /// `text` with every scalar outside printable ASCII (controls, space, DEL, non-ASCII) as `%XX` UTF-8 bytes.
    static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: printableASCII) ?? text
    }

    private static let printableASCII = CharacterSet(charactersIn: Unicode.Scalar(0x21)! ... Unicode.Scalar(0x7E)!)
}
