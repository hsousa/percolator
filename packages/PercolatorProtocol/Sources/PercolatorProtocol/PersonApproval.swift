import Foundation

/// The single-use ticket a person client (the signed app or its menu bar helper) gets over the daemon's XPC rendezvous
/// and sends as `Hello.personTicket` (87, #488, ADR 0005): 32 random bytes as 64 lowercase hex characters.
public enum PersonTicket {
    public static let hexLength = 64

    public static func isValid(_ ticket: String) -> Bool {
        ticket.utf8.count == hexLength && ticket.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

/// The XPC rendezvous's request (#489, #515, ADR 0007): an XPC dictionary whose `nonceKey` string is the `nonce` envelope
/// of the socket connection the ticket is for. A dictionary, not `Codable`: the daemon reads the message's audit token.
/// Not the socket wire (no `ProtocolVersion` bump): the app and the daemon ship in one bundle.
public enum PersonTicketRequest {
    public static let nonceKey = "nonce"
}

/// The rendezvous's answer: a dictionary with one fresh ticket under `ticketKey`, or without it when refused.
public enum PersonTicketReply {
    public static let ticketKey = "ticket"
}

/// The first frame a daemon sends on a local socket connection (`nonce` envelope, 93, #515, ADR 0007): a fresh per
/// connection value (64 lowercase hex, `PersonTicket.isValid`) a person client hands back over the XPC rendezvous so the
/// ticket it gets redeems only on this connection. A malformed nonce fails the envelope (clients skip it).
public struct ConnectionNonce: Codable, Sendable, Equatable {
    public var nonce: String

    public init(nonce: String) { self.nonce = nonce }

    private enum CodingKeys: String, CodingKey { case nonce }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nonce = try container.decode(String.self, forKey: .nonce)
        guard PersonTicket.isValid(nonce) else {
            throw DecodingError.dataCorruptedError(forKey: .nonce, in: container, debugDescription: "malformed connection nonce")
        }
    }
}

/// A person-only request from a client that isn't the person, raised to the person as the `person.approval` event; ends
/// with `person.approval.resolved` (its `id`). All text is daemon-worded. Added in 87 (#488, ADR 0005).
public struct PersonApprovalRequest: Codable, Hashable, Sendable, Identifiable {
    public static let maxSummaryBytes = 512
    public static let maxOriginBytes = 256
    public static let maxProvenanceBytes = 256

    /// Request id (uuid string), host-local.
    public var id: String
    /// What the asker wants, e.g. "Turn on remote access". Longer than `maxSummaryBytes` is cut on decode.
    public var summary: String
    /// Where it came from ("from the shell in <session> ▸ <tab>", "from <program> on <tty>, outside Percolator"). Display
    /// only, never a trust input. Longer than `maxOriginBytes` is cut on decode.
    public var origin: String
    /// ", after typing from <who>" when someone other than the person typed into the origin terminal recently. Malformed
    /// or longer than `maxProvenanceBytes` decodes as nil.
    public var provenance: String?
    /// When the daemon drops it unanswered.
    public var expiresAt: Date

    public init(id: String, summary: String, origin: String, provenance: String? = nil, expiresAt: Date) {
        self.id = id
        self.summary = summary
        self.origin = origin
        self.provenance = provenance
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, summary, origin, provenance, expiresAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        summary = Self.cut(try container.decode(String.self, forKey: .summary), to: Self.maxSummaryBytes)
        origin = Self.cut(try container.decode(String.self, forKey: .origin), to: Self.maxOriginBytes)
        let decodedProvenance = try? container.decodeIfPresent(String.self, forKey: .provenance)
        provenance = decodedProvenance.flatMap { $0.utf8.count <= Self.maxProvenanceBytes ? $0 : nil }
        expiresAt = try container.decode(Date.self, forKey: .expiresAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(summary, forKey: .summary)
        try container.encode(origin, forKey: .origin)
        try container.encodeIfPresent(provenance, forKey: .provenance)
        try container.encode(expiresAt, forKey: .expiresAt)
    }

    /// The longest prefix of whole characters within `maxBytes` UTF-8 bytes.
    static func cut(_ text: String, to maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var bytes = 0
        var end = text.startIndex
        for index in text.indices {
            let next = text.index(after: index)
            bytes += text[index..<next].utf8.count
            guard bytes <= maxBytes else { break }
            end = next
        }
        return String(text[..<end])
    }
}

/// `person.approval.answer`: the person's Allow once (`allow`) or Deny -> `.accepted`. Person-only, never approvable.
/// Added in 87 (#488, ADR 0005).
public struct PersonApprovalAnswerParams: Codable, Hashable, Sendable {
    public var id: String
    public var allow: Bool

    public init(id: String, allow: Bool) {
        self.id = id
        self.allow = allow
    }
}
