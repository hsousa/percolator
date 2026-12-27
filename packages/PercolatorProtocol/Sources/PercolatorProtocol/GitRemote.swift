import Foundation

/// One remote of a git project as `git config remote.<name>.url` holds it (#1411). Live on `Project.remotes`, never
/// persisted. Decoding refuses an empty name or url, or one past `maxNameLength`/`maxURLLength`.
public struct GitRemote: Codable, Hashable, Sendable {
    /// The most remotes a project carries (the daemon keeps the first, clients drop the rest).
    public static let maxPerProject = 32
    public static let maxNameLength = 256
    public static let maxURLLength = 2048

    public var name: String
    public var url: String

    public init(name: String, url: String) {
        self.name = name
        self.url = url
    }

    private enum CodingKeys: String, CodingKey { case name, url }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .name)
        let url = try container.decode(String.self, forKey: .url)
        guard Self.isAcceptable(name: name, url: url) else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: container, debugDescription: "remote out of bounds")
        }
        self.init(name: name, url: url)
    }

    /// Non-empty and within the limits: what the daemon publishes and clients accept.
    public static func isAcceptable(name: String, url: String) -> Bool {
        !name.isEmpty && !url.isEmpty && name.utf8.count <= maxNameLength && url.utf8.count <= maxURLLength
    }

    /// `url` without the userinfo of a `scheme://user:token@host/…` URL: an https remote often carries a token, which
    /// never leaves the host. scp-style `user@host:path` holds no secret and stays.
    public static func withoutCredentials(_ url: String) -> String {
        guard let schemeEnd = url.range(of: "://") else { return url }
        let rest = url[schemeEnd.upperBound...]
        let authorityEnd = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
        guard let at = rest[..<authorityEnd].lastIndex(of: "@") else { return url }
        return String(url[..<schemeEnd.upperBound]) + rest[rest.index(after: at)...]
    }

    /// The normalised key of `url`; nil for a local path or anything `RemoteKey` can't read.
    public var key: RemoteKey? { RemoteKey(parsing: url) }
}

/// THE remote normalisation rule (#1411): `host/path`, the host lowercased with no scheme, user or port, the path with
/// slashes and a trailing `.git` trimmed, compared case-insensitively (both stored lowercased). ssh, `ssh://` with a port,
/// https, scp-style `user@host:path`, a bare `host/owner/repo`, a bare `owner/repo` (github.com) and a web page of a repo
/// (`github.com/o/r/issues/12`, `gitlab.com/g/s/r/-/merge_requests/3`) all read as one key, and `ssh.github.com` as github.com
/// (`altssh.gitlab.com` as gitlab.com). github.com and bitbucket.org
/// keep two segments; other hosts keep every segment, so GitLab subgroups work. The port is dropped because one repo's ssh and https ports differ. Refused (nil): local paths,
/// `file:`, fewer than two path segments, `.`/`..` or empty segments, whitespace, control or format characters, a host
/// with anything but letters, digits, `.` and `-` (so no IPv6 literal), past `GitRemote.maxURLLength`. An ssh alias from
/// `~/.ssh/config` (`github-work:o/r`) stays its own host: nothing reads ssh config.
public struct RemoteKey: Hashable, Sendable, CustomStringConvertible {
    public let host: String
    /// Segments joined by `/`, lowercased, at least two.
    public let path: String

    public static let defaultHost = "github.com"
    /// Hosts whose repositories are always `owner/repo`: any later segment is a web page (`/issues/12`, `/discussions`).
    private static let twoSegmentHosts: Set<String> = ["github.com", "bitbucket.org"]
    private static let maxSegmentLength = 255

    public var description: String { "\(host)/\(path)" }

    public init?(host: String, path: String) {
        var host = host.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host == "ssh.github.com" { host = Self.defaultHost } // GitHub's ssh over port 443
        if host == "altssh.gitlab.com" { host = "gitlab.com" } // GitLab's
        guard Self.isHost(host) else { return nil }
        var segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        while segments.first == "" { segments.removeFirst() }
        while segments.last == "" { segments.removeLast() }
        // A GitLab page: `group/repo/-/issues/1`.
        if let dash = segments.firstIndex(of: "-") { segments = Array(segments[..<dash]) }
        if Self.twoSegmentHosts.contains(host), segments.count > 2 { segments = Array(segments.prefix(2)) }
        if var last = segments.last, last.lowercased().hasSuffix(".git") {
            last.removeLast(4)
            segments[segments.count - 1] = last
        }
        guard segments.count >= 2, segments.allSatisfy(Self.isSegment) else { return nil }
        self.host = host
        self.path = segments.joined(separator: "/").lowercased()
    }

    /// Reads any accepted spelling (see the type); nil otherwise.
    public init?(parsing raw: String) {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.utf8.count <= GitRemote.maxURLLength, Self.isPlain(text) else { return nil }
        if let schemeEnd = text.range(of: "://") {
            let scheme = text[..<schemeEnd.lowerBound].lowercased()
            guard ["https", "http", "ssh", "git", "git+ssh", "ssh+git"].contains(scheme),
                  let components = URLComponents(string: text), let host = components.host, !host.isEmpty else { return nil }
            self.init(host: host, path: components.path)
            return
        }
        // No scheme: a pasted page's `?query`/`#fragment` is not part of the path.
        let bare = text[..<(text.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? text.endIndex)]
        let firstSlash = bare.firstIndex(of: "/") ?? bare.endIndex
        if let colon = bare[..<firstSlash].firstIndex(of: ":") {
            // scp-style `[user@]host:path`.
            var host = bare[..<colon]
            if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
            self.init(host: String(host), path: String(bare[bare.index(after: colon)...]))
            return
        }
        let segments = bare.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = segments.first else { return nil }
        if !first.contains(".") {
            // `owner/repo` (GitHub owners have no dots).
            guard segments.count == 2 else { return nil }
            self.init(host: Self.defaultHost, path: String(bare))
        } else if segments.count >= 3 {
            self.init(host: String(first), path: segments.dropFirst().joined(separator: "/"))
        } else {
            return nil
        }
    }

    private static func isHost(_ host: String) -> Bool {
        !host.isEmpty && host.count <= 253 && !host.hasPrefix(".") && !host.hasPrefix("-") && !host.contains("..")
            && host.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "." || $0 == "-" }
    }

    private static func isSegment(_ segment: String) -> Bool {
        !segment.isEmpty && segment != "." && segment != ".." && segment.utf8.count <= maxSegmentLength
    }

    private static func isPlain(_ text: String) -> Bool {
        let disallowed = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(.illegalCharacters)
        return text.unicodeScalars.allSatisfy { !disallowed.contains($0) && $0.properties.generalCategory != .format }
    }
}

/// THE remote-to-project match (#1411): the projects with any remote whose key is `key`, by name then id. Callers pick
/// the projects to search: the origin host's for a request from a host (a panel, a tool), every connected host's only
/// for a link with no host. Several matches are the person's to pick, every time; nothing is remembered.
public enum ProjectResolver {
    public static func matches(_ key: RemoteKey, in projects: some Sequence<Project>) -> [Project] {
        projects
            .filter { $0.remotes?.contains { $0.key == key } == true }
            .sorted { ($0.name.lowercased(), $0.id.description) < ($1.name.lowercased(), $1.id.description) }
    }
}
