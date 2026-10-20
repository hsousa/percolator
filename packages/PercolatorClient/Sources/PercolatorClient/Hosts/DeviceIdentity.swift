import CryptoKit
import Foundation

public enum DeviceIdentityError: Error, Equatable {
    /// The stored key isn't a Curve25519 key. Never replaced: a new key would unpair this device from every host.
    case corruptKey
}

/// This install's Noise static key, created on first use and kept in the `SecretStore`.
public actor DeviceIdentity {
    static let account = "device-key"
    private let secrets: any SecretStore
    private var cached: Curve25519.KeyAgreement.PrivateKey?

    public init(secrets: any SecretStore) {
        self.secrets = secrets
    }

    /// Actor isolation serializes callers on this instance; across instances (or processes) the insert-if-absent
    /// decides, and the loser adopts the stored key. Nothing is cached until the key is stored.
    public func privateKey() throws -> Curve25519.KeyAgreement.PrivateKey {
        if let cached { return cached }
        var stored = try secrets.get(Self.account)
        if stored == nil {
            let fresh = Curve25519.KeyAgreement.PrivateKey()
            if try secrets.setIfAbsent(fresh.rawRepresentation, for: Self.account) {
                cached = fresh
                return fresh
            }
            stored = try secrets.get(Self.account)
        }
        guard let stored, let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: stored) else {
            throw DeviceIdentityError.corruptKey
        }
        cached = key
        return key
    }
}
