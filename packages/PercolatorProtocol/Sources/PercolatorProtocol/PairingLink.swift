import Foundation

/// `percolator://pair?v=1&k=…&t=…&x=…&n=…&u=…&u=…&s=…` (`percolator-dev` in Debug): what an invitation's QR code and link
/// carry. Shared by the daemon (formats) and the apps (parse). Validation is the same both ways.
public struct PairingLink: Equatable, Sendable {
    public static let releaseScheme = "percolator"
    public static let debugScheme = "percolator-dev"
    public static let schemes = [releaseScheme, debugScheme]
    public static let version = 1
    public static let maxURLs = 8
    public static let maxNameLength = DeviceName.maxLength
    static let maxLength = 2048
    static let maxRouteLength = 256
    private static let maxSeconds = 1e15

    public enum Failure: Error, Equatable {
        case notAPairingLink, unsupportedVersion, invalidHostKey, invalidToken, invalidExpiry
        case noRoutes, tooManyRoutes, invalidRoute, nameTooLong, tooLong
    }

    public var scheme: String
    /// The host's 32-byte Noise static key.
    public var hostKey: Data
    /// 16 random bytes; a bearer secret.
    public var token: Data
    /// Whole seconds; advisory (the host decides).
    public var expiresAt: Date
    public var hostName: String?
    /// 1 to 4 `ws://` or `wss://` URLs, in the order to try.
    public var urls: [String]
    /// The LAN subnets of the `urls` addresses (#969, `s=`): cleaned by `RemoteNetwork.lanSubnets` when formatted and
    /// parsed; empty from an older host (try every route).
    public var lanSubnets: [String]

    public init(scheme: String, hostKey: Data, token: Data, expiresAt: Date, hostName: String?, urls: [String], lanSubnets: [String] = []) {
        self.scheme = scheme
        self.hostKey = hostKey
        self.token = token
        self.expiresAt = expiresAt
        self.hostName = hostName
        self.urls = urls
        self.lanSubnets = lanSubnets
    }

    public static var currentScheme: String { PercolatorHome.isDebugBuild ? debugScheme : releaseScheme }

    public func formatted() throws(Failure) -> String {
        try validate()
        let seconds = expiresAt.timeIntervalSince1970
        guard seconds.isFinite, seconds >= 0, seconds < Self.maxSeconds else { throw .invalidExpiry }
        var parts = ["v=\(Self.version)", "k=\(hostKey.base64URL)", "t=\(token.base64URL)", "x=\(Int(seconds))"]
        if let hostName { parts.append("n=\(Self.encode(hostName))") }
        for url in urls { parts.append("u=\(Self.encode(url))") }
        for subnet in RemoteNetwork.lanSubnets(lanSubnets) { parts.append("s=\(Self.encode(subnet))") }
        let text = "\(scheme)://pair?" + parts.joined(separator: "&")
        guard text.utf8.count <= Self.maxLength else { throw .tooLong }
        return text
    }

    public static func parse(_ string: String) throws(Failure) -> PairingLink {
        guard string.utf8.count <= maxLength, let components = URLComponents(string: string),
              let scheme = components.scheme?.lowercased(), schemes.contains(scheme), components.host?.lowercased() == "pair",
              let query = components.percentEncodedQuery else { throw .notAPairingLink }
        var single: [String: String] = [:]
        var urls: [String] = []
        var subnets: [String] = []
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let halves = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard halves.count == 2, let value = String(halves[1]).removingPercentEncoding else { continue }
            let name = String(halves[0])
            if name == "u" {
                urls.append(value)
            } else if name == "s" {
                subnets.append(value)
            } else if single[name] == nil {
                single[name] = value
            }
        }
        guard single["v"] == String(version) else { throw .unsupportedVersion }
        guard let hostKey = single["k"].flatMap({ Data(base64URL: $0) }) else { throw .invalidHostKey }
        guard let token = single["t"].flatMap({ Data(base64URL: $0) }) else { throw .invalidToken }
        guard let seconds = single["x"].flatMap({ Int($0) }), seconds >= 0, Double(seconds) < maxSeconds else { throw .invalidExpiry }
        if let raw = single["n"], DeviceName.stripped(raw).count > maxNameLength { throw .nameTooLong }
        let name = single["n"].map(DeviceName.cleaned).flatMap { $0.isEmpty ? nil : $0 }
        let link = PairingLink(
            scheme: scheme, hostKey: hostKey, token: token, expiresAt: Date(timeIntervalSince1970: TimeInterval(seconds)),
            hostName: name, urls: urls, lanSubnets: RemoteNetwork.lanSubnets(subnets)
        )
        try link.validate()
        return link
    }

    func validate() throws(Failure) {
        guard hostKey.count == 32 else { throw .invalidHostKey }
        guard token.count == InvitationProofs.tokenLength else { throw .invalidToken }
        guard !urls.isEmpty else { throw .noRoutes }
        guard urls.count <= Self.maxURLs else { throw .tooManyRoutes }
        for url in urls where !Self.isValidRoute(url) { throw .invalidRoute }
        if let hostName, hostName.count > Self.maxNameLength { throw .nameTooLong }
    }

    private static func isValidRoute(_ route: String) -> Bool {
        guard route.utf8.count <= maxRouteLength, let components = URLComponents(string: route),
              let scheme = components.scheme?.lowercased(), scheme == "ws" || scheme == "wss",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return false }
        if let port = components.port, !(1...65535).contains(port) { return false }
        return true
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}
