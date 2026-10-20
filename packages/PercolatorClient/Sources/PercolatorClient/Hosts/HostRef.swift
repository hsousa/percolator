import Foundation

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
    /// `ws` or `wss`.
    public var url: URL
    /// Base64 of the daemon's 32-byte static key, set when the first handshake is approved.
    public var pinnedHostKey: String?
    /// True when the Keychain holds header secrets (e.g. Cloudflare Access) for this host.
    public var hasHeaderSecrets: Bool

    public init(id: String, name: String, url: URL, pinnedHostKey: String? = nil, hasHeaderSecrets: Bool = false) {
        self.id = id
        self.name = name
        self.url = url
        self.pinnedHostKey = pinnedHostKey
        self.hasHeaderSecrets = hasHeaderSecrets
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        url = try container.decode(URL.self, forKey: .url)
        pinnedHostKey = try container.decodeIfPresent(String.self, forKey: .pinnedHostKey)
        hasHeaderSecrets = try container.decodeIfPresent(Bool.self, forKey: .hasHeaderSecrets) ?? false
    }

    public var ref: HostRef { .remote(id) }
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
