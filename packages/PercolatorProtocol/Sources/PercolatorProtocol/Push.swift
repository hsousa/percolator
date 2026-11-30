import Foundation

/// The rules for a push relay (ADR 0033, #1125): what an origin is, the id and key sizes. THE rule for daemon config,
/// `push.register` and clients alike.
public enum PushRelay {
    /// The relay every host allows unless its `push.relays` says otherwise.
    public static let defaultOrigin = "https://push.butitworks.com"
    /// A relay device id is 128 random bits in the relay's own encoding; anything longer is refused.
    public static let maxDeviceIDLength = 128
    /// AES-256-GCM.
    public static let keyLength = 32
    static let maxOriginLength = 2048

    /// `string` as a canonical https origin (`https://host[:port]`, scheme and host lowercased, no default port, no
    /// trailing slash), or nil when it isn't one: another scheme, no host, user info, a path other than `/`, a query or
    /// a fragment.
    public static func origin(_ string: String) -> String? {
        guard string.utf8.count <= maxOriginLength, let components = URLComponents(string: string),
              components.scheme?.lowercased() == "https", let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else { return nil }
        guard host.unicodeScalars.allSatisfy({ $0.isASCII && !CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
        if let port = components.port, port != 443 {
            guard (1...65535).contains(port) else { return nil }
            return "https://\(host):\(port)"
        }
        return "https://\(host)"
    }

    /// Whether `id` can be a relay device id: 1...`maxDeviceIDLength` of `A-Z a-z 0-9 - _`.
    public static func isDeviceID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= maxDeviceIDLength
            && id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }
    }
}

/// `push.register` (158, #1125, ADR 0033): how this host pushes to the paired phone sending it. `relay` = the relay's
/// https origin, `id` = the phone's device id there, `key` = base64 of the 32-byte AES-256-GCM key unique to this
/// (phone, host) pair, `kinds` = what the phone wants pushed (unknown kinds dropped), `muted` = this host is muted on
/// the phone. Sent on every connect and whenever the phone's settings change; replaces the previous registration.
public struct PushRegisterParams: Codable, Hashable, Sendable {
    public var relay: String
    public var id: String
    public var key: String
    public var kinds: [NotificationKind]
    public var muted: Bool

    public init(relay: String, id: String, key: String, kinds: [NotificationKind], muted: Bool = false) {
        self.relay = relay
        self.id = id
        self.key = key
        self.kinds = kinds
        self.muted = muted
    }

    /// The key's raw bytes, or nil unless it is base64 of exactly `PushRelay.keyLength` bytes.
    public var keyBytes: Data? {
        guard let data = Data(base64Encoded: key), data.count == PushRelay.keyLength else { return nil }
        return data
    }

    private enum CodingKeys: String, CodingKey { case relay, id, key, kinds, muted }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        relay = try container.decode(String.self, forKey: .relay)
        id = try container.decode(String.self, forKey: .id)
        key = try container.decode(String.self, forKey: .key)
        kinds = try container.decode([LossyNotificationKind].self, forKey: .kinds).compactMap(\.kind)
        muted = try container.decodeIfPresent(Bool.self, forKey: .muted) ?? false
    }
}

/// What a device's push registration shows outside the daemon (`Device.push`, 158, #1125): never the relay id or key.
public struct DevicePush: Codable, Hashable, Sendable {
    public var registered: Bool
    public var kinds: [NotificationKind]
    public var muted: Bool

    public init(registered: Bool, kinds: [NotificationKind], muted: Bool) {
        self.registered = registered
        self.kinds = kinds
        self.muted = muted
    }

    private enum CodingKeys: String, CodingKey { case registered, kinds, muted }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        registered = try container.decode(Bool.self, forKey: .registered)
        kinds = (try? container.decodeIfPresent([LossyNotificationKind].self, forKey: .kinds))?.compactMap(\.kind) ?? []
        muted = (try? container.decodeIfPresent(Bool.self, forKey: .muted)) ?? false
    }
}

/// One kind string, or nil for an unknown string or a non-string.
struct LossyNotificationKind: Decodable {
    let kind: NotificationKind?

    init(from decoder: any Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        kind = raw.flatMap(NotificationKind.init(rawValue:))
    }
}
