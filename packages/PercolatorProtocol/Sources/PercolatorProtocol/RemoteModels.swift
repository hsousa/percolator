import Foundation

/// A device paired with this Mac for remote access. `id` is file-name safe ("d-" + 8 hex).
public struct Device: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// Base64 of the device's 32 raw Noise static public key bytes.
    public var publicKey: String
    public var addedAt: Date
    public var lastSeen: Date?

    public init(id: String, name: String, publicKey: String, addedAt: Date, lastSeen: Date? = nil) {
        self.id = id
        self.name = name
        self.publicKey = publicKey
        self.addedAt = addedAt
        self.lastSeen = lastSeen
    }
}

/// A pending pairing request shown to the person on the Mac.
public struct PairingInfo: Codable, Sendable, Equatable {
    public var id: String
    /// Six decimal digits, identical on both ends.
    public var code: String
    public var deviceName: String?
    public var expiresAt: Date

    public init(id: String, code: String, deviceName: String? = nil, expiresAt: Date) {
        self.id = id
        self.code = code
        self.deviceName = deviceName
        self.expiresAt = expiresAt
    }
}

public enum PairingOutcome: String, Codable, Sendable { case approved, denied, expired }

public struct PairingResult: Codable, Sendable, Equatable {
    public var id: String
    public var outcome: PairingOutcome

    public init(id: String, outcome: PairingOutcome) {
        self.id = id
        self.outcome = outcome
    }
}

public struct RemoteStatus: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// "host:port" actually bound.
    public var listening: [String]
    /// The last bind/listener failure, human readable.
    public var failure: String?
    /// Adopted remote connections.
    public var connections: Int
    /// The single pending pairing request, if a device is waiting for approval.
    public var pendingPairing: PairingInfo?
    /// The open invitation, if any; contains the secret, so local callers only.
    public var invitation: Invitation?
    public var invitationOnly: Bool?

    public init(enabled: Bool, listening: [String], failure: String? = nil, connections: Int, pendingPairing: PairingInfo? = nil, invitation: Invitation? = nil, invitationOnly: Bool? = nil) {
        self.enabled = enabled
        self.listening = listening
        self.failure = failure
        self.connections = connections
        self.pendingPairing = pendingPairing
        self.invitation = invitation
        self.invitationOnly = invitationOnly
    }
}
