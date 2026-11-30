import Foundation
import PercolatorProtocol
import Security

/// One random AES-256-GCM key per paired host (ADR 0033), in the keychain next to that host's header secrets (the
/// notification extension reads them from the shared group). Made when push is first enabled for the host, reused after,
/// deleted with the host (`HostRegistry.remove`): pushes it still sends can't be decrypted and are dropped.
public struct PushHostKeys: Sendable {
    public let secrets: any SecretStore
    private let random: @Sendable () -> Data

    public init(secrets: any SecretStore, random: @escaping @Sendable () -> Data = PushHostKeys.randomKey) {
        self.secrets = secrets
        self.random = random
    }

    /// The keychain account of host `id`'s key.
    public static func account(_ id: String) -> String { "push.key.\(id)" }

    /// Host `id`'s key, made and stored first if it has none. Throws when the keychain refuses.
    public func key(for id: String) throws -> Data {
        let made = random()
        if let stored = try secrets.get(Self.account(id)) {
            if stored.count == PushRelay.keyLength { return stored }
            // Unusable: replaced (the host gets the new one with its next `push.register`).
            try secrets.set(made, for: Self.account(id))
            return made
        }
        if try secrets.setIfAbsent(made, for: Self.account(id)) { return made }
        // Another writer made one meanwhile: that one stands.
        guard let stored = try existing(for: id) else { throw KeychainSecretStore.Failure(status: errSecItemNotFound) }
        return stored
    }

    /// Host `id`'s key, nil when it has none (a stored value of the wrong length counts as none).
    public func existing(for id: String) throws -> Data? {
        guard let data = try secrets.get(Self.account(id)) else { return nil }
        return data.count == PushRelay.keyLength ? data : nil
    }

    public static let randomKey: @Sendable () -> Data = {
        var bytes = [UInt8](repeating: 0, count: PushRelay.keyLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return Data(bytes)
    }
}
