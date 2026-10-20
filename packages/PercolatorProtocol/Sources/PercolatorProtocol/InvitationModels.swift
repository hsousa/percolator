import Foundation

/// The proof a device sends in `Hello` when it pairs from an invitation link.
public struct InvitationProof: Codable, Hashable, Sendable {
    public var id: String
    public var proof: String

    public init(id: String, proof: String) {
        self.id = id
        self.proof = proof
    }
}

/// What the host answers `invitation.create` with, and `remote.status` while one is open.
public struct Invitation: Codable, Hashable, Sendable {
    /// `InvitationProofs.id(token:)`.
    public var id: String
    /// `PairingLink.formatted()`.
    public var link: String
    public var urls: [String]
    /// base64url of the 32-byte host key.
    public var hostKey: String
    public var expiresAt: Date

    public init(id: String, link: String, urls: [String], hostKey: String, expiresAt: Date) {
        self.id = id
        self.link = link
        self.urls = urls
        self.hostKey = hostKey
        self.expiresAt = expiresAt
    }
}

public enum InvitationOutcome: String, Codable, Sendable {
    case paired, expired, cancelled
}

/// How an invitation ended. Carries no state.
public struct InvitationResult: Codable, Hashable, Sendable {
    public var id: String
    public var outcome: InvitationOutcome
    public var device: Device?

    public init(id: String, outcome: InvitationOutcome, device: Device? = nil) {
        self.id = id
        self.outcome = outcome
        self.device = device
    }
}
