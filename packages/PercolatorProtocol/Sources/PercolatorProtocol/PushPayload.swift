import CryptoKit
import Foundation

/// What a host pushes to a phone through the relay (#1126, ADR 0033): JSON sealed with the (phone, host) key. Not on the
/// daemon wire; shared so the phone's notification service extension opens what the host sealed. Read
/// `docs/internals/push.md` before changing a field, the seal or the hints.
public enum PushSeal {
    /// The leading byte of every sealed payload: its format (this seal over the JSON below).
    public static let version: UInt8 = 1
    static let nonceLength = 12
    static let tagLength = 16
    /// The relay takes a base64 payload of at most 3072 characters: 2304 bytes sealed.
    public static let maxBase64Length = 3072
    public static let maxSealedBytes = maxBase64Length / 4 * 3
    /// The most JSON that seals within `maxSealedBytes` (version byte, nonce and tag around it).
    public static let maxPlaintextBytes = maxSealedBytes - 1 - nonceLength - tagLength
    /// Hex characters kept of a hint tag (64 bits: unique enough per phone, opaque to the relay).
    static let tagHexLength = 32

    public enum Failure: Error, Equatable {
        case badKey, tooShort, unknownVersion(UInt8), tooLarge
    }

    /// `version || nonce || ciphertext || tag`: AES-256-GCM under `key` with a random 96-bit nonce, AAD = the relay
    /// device id (a payload sealed for one phone never opens as another's).
    public static func seal(_ plaintext: Data, key: Data, deviceID: String) throws -> Data {
        guard key.count == PushRelay.keyLength else { throw Failure.badKey }
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(), authenticating: Data(deviceID.utf8))
        return Data([version]) + Data(box.nonce) + box.ciphertext + box.tag
    }

    /// The JSON `seal` sealed; throws when the key, the device id or any byte differs.
    public static func open(_ sealed: Data, key: Data, deviceID: String) throws -> Data {
        guard key.count == PushRelay.keyLength else { throw Failure.badKey }
        guard sealed.count >= 1 + nonceLength + tagLength else { throw Failure.tooShort }
        let bytes = Data(sealed)
        guard bytes[0] == version else { throw Failure.unknownVersion(bytes[0]) }
        let nonce = try AES.GCM.Nonce(data: bytes[1..<(1 + nonceLength)])
        let box = try AES.GCM.SealedBox(
            nonce: nonce, ciphertext: bytes[(1 + nonceLength)..<(bytes.count - tagLength)], tag: bytes[(bytes.count - tagLength)...])
        return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data(deviceID.utf8))
    }

    /// An opaque hint the relay sees (`thread`, `collapse`): HMAC-SHA256(key, label || value), first 128 bits in hex.
    /// Stable for one phone, different for every other phone (each has its own key).
    public static func tag(_ label: String, _ value: String, key: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data((label + value).utf8), using: SymmetricKey(data: key))
        return String(Data(mac).map { String(format: "%02x", $0) }.joined().prefix(tagHexLength))
    }
}

/// An alert push's sealed JSON (`v` 1).
public struct PushAlert: Codable, Equatable, Sendable {
    public var v: Int
    public var hostID: String
    public var hostName: String
    /// The session it is about; nil for a test push (`kind` `test`, #1131): omitted.
    public var sessionID: SessionID?
    /// The agent it is about (#1454): a tap shows its tab. Omitted for the session's own news and by older hosts.
    public var agentID: AgentID?
    /// The `HostNotification.id`: the clear names it.
    public var notificationID: String
    public var kind: NotificationKind
    /// `NotificationText`, as the Mac shows a remote host's.
    public var title: String
    public var body: String
    /// A terminal's source line (`NotificationText.subtitle`); omitted when empty.
    public var subtitle: String?
    /// A waiting tool approval (Allow / Deny on the phone).
    public var approval: HostNotificationApproval?
    /// The host's sessions waiting on the person (a pending request or site approval) when it sent this.
    public var needsYouCount: Int
    public var sentAt: Date

    public init(
        hostID: String, hostName: String, sessionID: SessionID?, agentID: AgentID? = nil, notificationID: String, kind: NotificationKind, title: String,
        body: String, subtitle: String? = nil, approval: HostNotificationApproval? = nil, needsYouCount: Int, sentAt: Date
    ) {
        v = 1
        self.hostID = hostID
        self.hostName = hostName
        self.sessionID = sessionID
        self.agentID = agentID
        self.notificationID = notificationID
        self.kind = kind
        self.title = title
        self.body = body
        self.subtitle = subtitle.flatMap { $0.isEmpty ? nil : $0 }
        self.approval = approval
        self.needsYouCount = needsYouCount
        self.sentAt = sentAt
    }

    /// This alert as JSON of at most `maxBytes`: the body shortened first (ending "…"), then the subtitle, then the
    /// title; nil when even all three empty don't fit.
    public func fittedJSON(maxBytes: Int = PushSeal.maxPlaintextBytes) -> Data? {
        let encoder = PercolatorJSON.encoder()
        var alert = self
        func encoded() -> Data? { try? encoder.encode(alert) }
        guard var data = encoded() else { return nil }
        let fields: [WritableKeyPath<PushAlert, String>] = [\.body, \.subtitleText, \.title]
        for field in fields {
            while data.count > maxBytes, !alert[keyPath: field].isEmpty {
                // Drop whole characters from the end until their UTF-8 bytes cover what is over plus the ellipsis (an
                // escaped character drops more JSON than its bytes; the loop re-checks).
                var text = alert[keyPath: field]
                if text.hasSuffix(PushAlert.ellipsis) { text.removeLast() }
                var needed = data.count - maxBytes + PushAlert.ellipsis.utf8.count
                while needed > 0, let last = text.last {
                    needed -= String(last).utf8.count
                    text.removeLast()
                }
                alert[keyPath: field] = text.isEmpty ? "" : text + PushAlert.ellipsis
                guard let next = encoded() else { return nil }
                data = next
            }
        }
        return data.count <= maxBytes ? data : nil
    }

    static let ellipsis = "…"

    private var subtitleText: String {
        get { subtitle ?? "" }
        set { subtitle = newValue.isEmpty ? nil : newValue }
    }
}

/// A clear push's sealed JSON (`v` 1): these notifications resolved; remove them.
public struct PushClear: Codable, Equatable, Sendable {
    public var v: Int
    public var hostID: String
    public var notificationIDs: [String]
    public var needsYouCount: Int
    /// When the host sent it (#1129): the phone keeps the newest count of a host (a silent clear may arrive after a newer
    /// alert). Optional: absent in clears of hosts before it (or malformed) = unordered.
    public var sentAt: Date?

    public init(hostID: String, notificationIDs: [String], needsYouCount: Int, sentAt: Date? = nil) {
        v = 1
        self.hostID = hostID
        self.notificationIDs = notificationIDs
        self.needsYouCount = needsYouCount
        self.sentAt = sentAt
    }

    private enum CodingKeys: String, CodingKey { case v, hostID, notificationIDs, needsYouCount, sentAt }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        v = try container.decode(Int.self, forKey: .v)
        hostID = try container.decode(String.self, forKey: .hostID)
        notificationIDs = try container.decode([String].self, forKey: .notificationIDs)
        needsYouCount = try container.decode(Int.self, forKey: .needsYouCount)
        sentAt = try? container.decodeIfPresent(Date.self, forKey: .sentAt)
    }
}
