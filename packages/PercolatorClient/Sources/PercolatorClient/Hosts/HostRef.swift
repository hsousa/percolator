import Foundation
import PercolatorProtocol

/// Which daemon: this Mac's, or a registered remote host.
public enum HostRef: Hashable, Sendable, Codable, RawRepresentable {
    case local
    case remote(String)

    /// `local` or `remote:<id>`: stable, usable as a JSON key.
    public var rawValue: String {
        switch self {
        case .local: "local"
        case .remote(let id): "remote:\(id)"
        }
    }

    public init?(rawValue: String) {
        if rawValue == "local" {
            self = .local
        } else if rawValue.hasPrefix("remote:"), rawValue.count > "remote:".count {
            self = .remote(String(rawValue.dropFirst("remote:".count)))
        } else {
            return nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard let ref = HostRef(rawValue: value) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a host reference: \(value)"))
        }
        self = ref
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A remote daemon this client can connect to.
public struct RemoteHost: Hashable, Sendable, Codable, Identifiable {
    /// `h-` + 8 hex digits: safe as a file name and in a Keychain account.
    public var id: String
    public var name: String
    /// Whether `name` follows what the host calls itself (#974); false once the person typed one.
    public var followsHostName = false
    /// The name the host last reported (its link or `HostSettings.name`), cleaned; kept so it shows offline.
    public var reportedName: String?
    /// Every address the host can be reached at (`ws` or `wss`), in stored order; never empty. The first is `url`.
    public private(set) var urls: [URL]
    /// Base64 of the daemon's 32-byte static key, set when the first handshake is approved.
    public var pinnedHostKey: String?
    /// True when the Keychain holds header secrets (e.g. Cloudflare Access) for this host.
    public var hasHeaderSecrets: Bool
    /// The route that last completed a handshake; always one of `urls` (or nil).
    public private(set) var lastGoodURL: URL?
    /// The routes the host itself reported (its welcome or an invitation link) rather than the person typed; always
    /// a subset of `urls`. A new report puts its routes first and keeps the omitted ones while there is room
    /// (`HostRegistry.applyAdvertised`); they are dialled without header secrets.
    public private(set) var advertisedURLs: [URL] = []
    /// The LAN subnets of the host's address routes (#969: its link or latest welcome), cleaned by
    /// `RemoteNetwork.lanSubnets`; nil = not known (an older host): every route is dialled (`LANRoutes`).
    public private(set) var lanSubnets: [String]?

    /// The first route: what older readers of `hosts.json` use. Setting it replaces the first route only and doesn't
    /// check that the new URL isn't one of the other routes (`HostRegistry` refuses that with `duplicateURL`).
    public var url: URL {
        get { urls[0] }
        set { setRoutes([newValue] + urls.dropFirst()) }
    }

    /// The order to try on every connect: the last route that worked first, then the rest in stored order.
    public var routes: [URL] {
        guard let lastGoodURL, let index = urls.firstIndex(of: lastGoodURL), index > 0 else { return urls }
        var ordered = urls
        ordered.remove(at: index)
        return [lastGoodURL] + ordered
    }

    public init(id: String, name: String, url: URL, pinnedHostKey: String? = nil, hasHeaderSecrets: Bool = false) {
        self.init(id: id, name: name, urls: [url], pinnedHostKey: pinnedHostKey, hasHeaderSecrets: hasHeaderSecrets)
    }

    /// `urls` must not be empty (the first is `url`).
    public init(id: String, name: String, urls: [URL], pinnedHostKey: String? = nil, hasHeaderSecrets: Bool = false,
                lastGoodURL: URL? = nil, advertisedURLs: [URL] = []) {
        precondition(!urls.isEmpty, "a host needs at least one route")
        self.id = id
        self.name = name
        self.urls = urls
        self.pinnedHostKey = pinnedHostKey
        self.hasHeaderSecrets = hasHeaderSecrets
        self.lastGoodURL = lastGoodURL.flatMap { urls.contains($0) ? $0 : nil }
        self.advertisedURLs = advertisedURLs.filter { urls.contains($0) }
    }

    /// `routes`, each marked as typed or host-origin (for the connector: header secrets go to typed ones only).
    public var classifiedRoutes: [RemoteRoute] {
        routes.map { RemoteRoute(url: $0, hostOrigin: advertisedURLs.contains($0)) }
    }

    /// Replaces all routes (not empty); `lastGoodURL` stays only if it is still one of them.
    public mutating func setRoutes(_ newRoutes: [URL]) {
        precondition(!newRoutes.isEmpty, "a host needs at least one route")
        urls = newRoutes
        if let lastGoodURL, !newRoutes.contains(lastGoodURL) { self.lastGoodURL = nil }
        advertisedURLs = advertisedURLs.filter { newRoutes.contains($0) }
    }

    /// Marks which routes came from the host; only members of `urls` are kept.
    public mutating func setAdvertised(_ routes: [URL]) {
        advertisedURLs = routes.filter { urls.contains($0) }
    }

    public mutating func setLANSubnets(_ subnets: [String]) {
        lanSubnets = RemoteNetwork.lanSubnets(subnets)
    }

    /// Remembers the route that worked; ignored when it isn't one of the routes.
    public mutating func setLastGood(_ route: URL?) {
        lastGoodURL = route.flatMap { urls.contains($0) ? $0 : nil }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, followsHostName, reportedName, url, urls, pinnedHostKey, hasHeaderSecrets, lastGoodURL, advertisedURLs, lanSubnets
    }

    /// One element of a possibly hostile `lanSubnets` array: a non-string becomes nil instead of failing.
    private struct LenientString: Decodable {
        let value: String?
        init(from decoder: any Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    /// One element of a possibly hostile `urls` array: anything that isn't a URL string becomes nil instead of failing.
    private struct LenientURL: Decodable {
        let value: URL?
        init(from decoder: any Decoder) throws {
            value = (try? decoder.singleValueContainer().decode(String.self)).flatMap { URL(string: $0) }
        }
    }

    /// `url` is required and always the first route. `urls` is optional and lenient (not an array, odd elements):
    /// what can't be read is skipped, so the host is never lost. Validation and the cap are the registry's.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let first = try container.decode(URL.self, forKey: .url)
        let extra = ((try? container.decodeIfPresent([LenientURL].self, forKey: .urls)) ?? nil)?.compactMap(\.value) ?? []
        urls = [first] + extra.filter { $0 != first }
        pinnedHostKey = try container.decodeIfPresent(String.self, forKey: .pinnedHostKey)
        hasHeaderSecrets = try container.decodeIfPresent(Bool.self, forKey: .hasHeaderSecrets) ?? false
        let good = (try? container.decodeIfPresent(URL.self, forKey: .lastGoodURL)) ?? nil
        lastGoodURL = good.flatMap { urls.contains($0) ? $0 : nil }
        let advertised = ((try? container.decodeIfPresent([LenientURL].self, forKey: .advertisedURLs)) ?? nil)?.compactMap(\.value) ?? []
        advertisedURLs = advertised.filter { urls.contains($0) }
        lanSubnets = ((try? container.decodeIfPresent([LenientString].self, forKey: .lanSubnets)) ?? nil)
            .map { RemoteNetwork.lanSubnets($0.compactMap(\.value)) }
        let reported = ((try? container.decodeIfPresent(String.self, forKey: .reportedName)) ?? nil).map(DeviceName.cleaned) ?? ""
        reportedName = reported.isEmpty ? nil : reported
        followsHostName = ((try? container.decodeIfPresent(Bool.self, forKey: .followsHostName)) ?? nil)
            ?? Self.looksLikeHostName(name, urls: urls)
    }

    /// For an entry saved before #974, which didn't say whether the name was typed: one of its routes' hosts, or a
    /// dotted name without spaces (`claudia.local`), is the default an older link carried, numbered or not
    /// (`claudia.local 2`).
    private static func looksLikeHostName(_ name: String, urls: [URL]) -> Bool {
        var words = name.lowercased().split(separator: " ", omittingEmptySubsequences: false)
        if words.count > 1, let last = words.last, Int(last) != nil { words.removeLast() }
        let key = words.joined(separator: " ")
        if urls.contains(where: { $0.host()?.lowercased() == key }) { return true }
        return key.contains(".") && !key.contains(where: \.isWhitespace)
    }

    /// `url` is always written (first route, for older readers); `urls` only with more than one route.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(followsHostName, forKey: .followsHostName)
        try container.encodeIfPresent(reportedName, forKey: .reportedName)
        try container.encode(urls[0], forKey: .url)
        if urls.count > 1 { try container.encode(urls, forKey: .urls) }
        try container.encodeIfPresent(pinnedHostKey, forKey: .pinnedHostKey)
        try container.encode(hasHeaderSecrets, forKey: .hasHeaderSecrets)
        try container.encodeIfPresent(lastGoodURL, forKey: .lastGoodURL)
        if !advertisedURLs.isEmpty { try container.encode(advertisedURLs, forKey: .advertisedURLs) }
        try container.encodeIfPresent(lanSubnets, forKey: .lanSubnets)
    }

    public var ref: HostRef { .remote(id) }
}

/// One route to try: typed by the person, or reported by the host (`hostOrigin`: never sent header secrets, and a key
/// mismatch on it is only "unreachable").
public struct RemoteRoute: Hashable, Sendable {
    public var url: URL
    public var hostOrigin: Bool

    public init(url: URL, hostOrigin: Bool) {
        self.url = url
        self.hostOrigin = hostOrigin
    }
}

/// Lets `[HostRef: V]` encode as a JSON object keyed by `rawValue` (not as a flat array).
extension HostRef: CodingKeyRepresentable {
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public var codingKey: any CodingKey { Key(stringValue: rawValue) }

    public init?<T: CodingKey>(codingKey: T) {
        self.init(rawValue: codingKey.stringValue)
    }
}
