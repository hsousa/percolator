import Foundation

/// Canonicalizes a host/URL to its registrable domain ("site", eTLD+1) for per-site browser approval (#321).
/// Algorithm per publicsuffix.org: longest matching rule (exact, `*.x` wildcard, `!x` exception wins and drops its
/// leftmost label); default rule `*` = last label; site = suffix + one label, or the host itself when it is a suffix.
public enum PublicSuffix {
    /// Rule sets parsed once from the generated `PublicSuffixData` (real PSL, ICANN + PRIVATE sections).
    static let exactRules = rules(PublicSuffixData.exactRules)
    static let wildcardRules = rules(PublicSuffixData.wildcardRules)
    static let exceptionRules = rules(PublicSuffixData.exceptionRules)

    private static func rules(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").map(String.init))
    }

    private static let forbiddenHostScalars = Set("@%/\\?#<>^|[]".unicodeScalars)

    public static func site(forURL url: String) -> String? {
        // Chromium treats `\` as `/` for http(s), Foundation does not: refuse anything the two could parse differently.
        guard url.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7f && $0 != "\\" }) else { return nil }
        // Foundation may normalize a non-ASCII authority (fullwidth dot, IDNA); refuse it as written.
        if let schemeEnd = url.range(of: "://") {
            let authority = url[schemeEnd.upperBound...].prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            guard authority.unicodeScalars.allSatisfy({ $0.value < 0x80 }) else { return nil }
        }
        guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.host else { return nil }
        return site(forHost: host)
    }

    /// What one browser approval of `url` covers (ADR 0024): a private host's own key, else the site.
    public static func approvalSite(forURL url: String) -> String? {
        guard let site = site(forURL: url), let host = URLComponents(string: url)?.host else { return nil }
        return PrivateHost.key(forHost: host) ?? site
    }

    /// nil = not a usable site (empty, invalid, over-long, control/space characters, empty label).
    public static func site(forHost raw: String) -> String? {
        var host = raw.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, host.utf8.count <= 253,
              host.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7f }) else { return nil }
        if host.contains(":") {
            return host.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0)
                || $0 == ":" || $0 == "." }) ? host : nil
        }
        guard !host.unicodeScalars.contains(where: { forbiddenHostScalars.contains($0) }) else { return nil }
        if isIPv4(host) { return host }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !labels.contains("") else { return nil }
        // WHATWG: a numeric last label (digits or 0x...) is an IPv4 form, never a DNS name.
        if let last = labels.last, last.allSatisfy({ $0.isASCII && $0.isNumber }) || last.hasPrefix("0x") { return nil }
        guard labels.count > 1 else { return host }
        let suffixLabels = suffixLabelCount(labels)
        return labels.suffix(min(labels.count, suffixLabels + 1)).joined(separator: ".")
    }

    /// Number of labels of the public suffix of `labels` (>= 1).
    private static func suffixLabelCount(_ labels: [String]) -> Int {
        var best = 1  // default rule `*`
        for count in 1...labels.count {
            let candidate = labels.suffix(count).joined(separator: ".")
            if exceptionRules.contains(candidate) { return count - 1 }
            if exactRules.contains(candidate)
                || (count >= 2 && wildcardRules.contains(labels.suffix(count - 1).joined(separator: "."))) {
                best = count
            }
        }
        return best
    }

    private static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            // No leading zero: the browser reads one as octal, another address.
            !part.isEmpty && (part == "0" || part.first != "0") && part.allSatisfy { $0.isASCII && $0.isNumber }
                && Int(part).map { $0 <= 255 } == true
        }
    }
}
