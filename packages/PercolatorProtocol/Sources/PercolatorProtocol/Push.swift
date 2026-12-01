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
/// `registered` false with a delivery = the relay said the device is gone (its registration was dropped). The last
/// delivery (162, #1131): when the host last sent it a push, what the relay made of it and a short error; all optional,
/// malformed -> nil.
public struct DevicePush: Codable, Hashable, Sendable {
    public var registered: Bool
    public var kinds: [NotificationKind]
    public var muted: Bool
    public var lastSentAt: Date?
    public var lastResult: PushDeliveryResult?
    public var lastError: String?

    public init(
        registered: Bool, kinds: [NotificationKind], muted: Bool, lastSentAt: Date? = nil, lastResult: PushDeliveryResult? = nil,
        lastError: String? = nil
    ) {
        self.registered = registered
        self.kinds = kinds
        self.muted = muted
        self.lastSentAt = lastSentAt
        self.lastResult = lastResult
        self.lastError = lastError
    }

    private enum CodingKeys: String, CodingKey { case registered, kinds, muted, lastSentAt, lastResult, lastError }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        registered = try container.decode(Bool.self, forKey: .registered)
        kinds = (try? container.decodeIfPresent([LossyNotificationKind].self, forKey: .kinds))?.compactMap(\.kind) ?? []
        muted = (try? container.decodeIfPresent(Bool.self, forKey: .muted)) ?? false
        lastSentAt = (try? container.decodeIfPresent(Date.self, forKey: .lastSentAt)) ?? nil
        lastResult = (try? container.decodeIfPresent(String.self, forKey: .lastResult)).flatMap(PushDeliveryResult.init(rawValue:))
        lastError = (try? container.decodeIfPresent(String.self, forKey: .lastError)) ?? nil
    }
}

/// What the relay made of one push (162, #1131): accepted (2xx), the device id unknown or gone (404/410), another
/// answer or a transport failure, or no answer within the sender's deadline.
public enum PushDeliveryResult: String, Codable, Hashable, Sendable, CaseIterable {
    case ok, gone, relayError, timeout
}

/// `push.test` (162, #1131): one device, or every push-registered one (nil). Strict: a malformed id fails the request
/// (never widens to every device).
public struct PushTestParams: Codable, Hashable, Sendable {
    public var deviceID: String?

    public init(deviceID: String? = nil) {
        self.deviceID = deviceID
    }
}

/// One device's answer to `push.test` (162, #1131).
public struct PushTestResult: Codable, Hashable, Sendable {
    public var deviceID: String
    public var outcome: PushTestOutcome
    /// Short words for `relayError` (the relay's status or the transport's failure); nil otherwise.
    public var error: String?

    public init(deviceID: String, outcome: PushTestOutcome, error: String? = nil) {
        self.deviceID = deviceID
        self.outcome = outcome
        self.error = error
    }

    private enum CodingKeys: String, CodingKey { case deviceID, outcome, error }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decode(String.self, forKey: .deviceID)
        outcome = (try? container.decode(String.self, forKey: .outcome)).flatMap(PushTestOutcome.init(rawValue:)) ?? .unknown
        error = (try? container.decodeIfPresent(String.self, forKey: .error)) ?? nil
    }
}

/// A test push's fate per device: a relay answer (`PushDeliveryResult`'s), or why it wasn't sent.
public enum PushTestOutcome: String, Codable, Hashable, Sendable {
    case ok, gone, relayError, timeout
    /// The phone muted this host.
    case muted
    /// The device's relay isn't in `push.relays` any more.
    case relayNotAllowed
    /// The device has no push registration.
    case notRegistered
    /// A newer host's outcome this build doesn't know.
    case unknown

    public init(_ result: PushDeliveryResult) {
        switch result {
        case .ok: self = .ok
        case .gone: self = .gone
        case .relayError: self = .relayError
        case .timeout: self = .timeout
        }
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
