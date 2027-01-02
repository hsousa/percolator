import Foundation

/// What may be cloned into a project (#1726): THE parser of a typed, pasted or linked address, for the form and again for
/// the daemon, which never trusts a client's. Hostile text is the normal case: what comes out is one URL over https, http,
/// ssh or git that can't read as an option, a local path or a `helper::` transport.
public struct CloneSource: Hashable, Sendable {
    /// What git is given. Never carries a password, and no user over http(s): a token pasted there would be stored in the
    /// clone's config.
    public let url: String
    /// Lowercased, no port. An ssh alias from `~/.ssh/config` is its own host.
    public let host: String
    /// The project's folder name: the last path segment without `.git`, spelled as given.
    public let name: String
    /// How the person reads it: `owner/repo` on github.com, else `url`.
    public let title: String

    public enum Refusal: Error, Hashable, Sendable {
        /// Not an address of a repository on a git host.
        case notAnAddress
        /// It holds a password, which Percolator doesn't take.
        case password
    }

    /// Reads a URL, `user@host:path`, `host/owner/repo` or `owner/repo` (github.com). A repository's web page
    /// (`/issues/12`, `/-/merge_requests/3`) reads as the repository.
    public init(parsing raw: String) throws(Refusal) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= GitRemote.maxURLLength, Self.isPlain(text), !text.contains("::") else { throw .notAnAddress }
        if let end = text.range(of: "://") {
            try self.init(scheme: text[..<end.lowerBound].lowercased(), text: text)
            return
        }
        let firstSlash = text.firstIndex(of: "/") ?? text.endIndex
        if let colon = text[..<firstSlash].firstIndex(of: ":") {
            try self.init(scp: text[..<colon], path: String(text[text.index(after: colon)...]))
            return
        }
        let bare = text[..<(text.firstIndex { $0 == "?" || $0 == "#" } ?? text.endIndex)]
        let segments = bare.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = segments.first, !first.isEmpty, !first.hasPrefix("~"), first != ".", first != ".." else { throw .notAnAddress }
        if first.contains(".") {
            guard segments.count >= 3 else { throw .notAnAddress }
            try self.init(scheme: "https", text: "https://\(bare)")
        } else {
            guard segments.count == 2 || (segments.count == 3 && segments[2].isEmpty) else { throw .notAnAddress }
            try self.init(scheme: "https", text: "https://\(RemoteKey.defaultHost)/\(bare)")
        }
    }

    private init(scheme: String, text: String) throws(Refusal) {
        let transports = ["https": "https", "http": "http", "ssh": "ssh", "git+ssh": "ssh", "ssh+git": "ssh", "git": "git"]
        guard let transport = transports[scheme], let parts = URLComponents(string: text),
              let host = parts.host?.lowercased(), Self.isHost(host) else { throw .notAnAddress }
        if parts.password != nil { throw .password }
        let isWeb = transport == "https" || transport == "http"
        guard isWeb || (parts.query == nil && parts.fragment == nil) else { throw .notAnAddress }
        var user = ""
        if transport == "ssh", let name = parts.user {
            guard Self.isUser(name) else { throw .notAnAddress }
            user = "\(name)@"
        }
        var segments = parts.percentEncodedPath.split(separator: "/").map(String.init)
        if isWeb {
            if let dash = segments.firstIndex(of: "-") { segments = Array(segments[..<dash]) }
            if RemoteKey.twoSegmentHosts.contains(host), segments.count > 2 { segments = Array(segments.prefix(2)) }
        }
        let port = parts.port.map { ":\($0)" } ?? ""
        try self.init(url: "\(transport)://\(user)\(host)\(port)/\(segments.joined(separator: "/"))", host: host, segments: segments)
    }

    private init(scp address: Substring, path: String) throws(Refusal) {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard let host = parts.last?.lowercased(), parts.count <= 2, Self.isHost(host), parts.count == 1 || Self.isUser(String(parts[0])),
              !path.hasPrefix(":") else { throw .notAnAddress }
        try self.init(url: "\(address):\(path)", host: host, segments: path.split(separator: "/").map(String.init))
    }

    /// `segments`: the path's, as written in `url`.
    private init(url: String, host: String, segments: [String]) throws(Refusal) {
        let names = segments.map { $0.removingPercentEncoding }
        // ssh and git take a path that starts with a dash for an option on the other side.
        guard !segments.isEmpty, names.allSatisfy({ name in
            name.map { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix("-") && !$0.contains("/")
                && $0.first != " " && $0.last != " " && Self.isPlain($0.replacing(" ", with: "")) } ?? false
        }), var name = names.last ?? nil else { throw .notAnAddress }
        if name.lowercased().hasSuffix(".git") { name.removeLast(4) }
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255 else { throw .notAnAddress }
        if RemoteKey.twoSegmentHosts.contains(host), segments.count != 2 { throw .notAnAddress }
        self.url = url
        self.host = host
        self.name = name
        title = host == RemoteKey.defaultHost ? "\(names[0] ?? "")/\(name)" : url
    }

    private static func isHost(_ host: String) -> Bool {
        !host.isEmpty && host.count <= 253 && !host.hasPrefix(".") && !host.hasPrefix("-") && !host.contains("..")
            && host.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || "._-".unicodeScalars.contains($0) }
    }

    private static func isUser(_ user: String) -> Bool {
        !user.isEmpty && !user.hasPrefix("-") && user.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-+".unicodeScalars.contains($0))
        }
    }

    /// No space, control or invisible character; no backslash, which some tools read as a slash.
    private static func isPlain(_ text: String) -> Bool {
        let disallowed = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(.illegalCharacters)
        return text.unicodeScalars.allSatisfy { !disallowed.contains($0) && $0 != "\\" && $0.properties.generalCategory != .format }
    }
}
