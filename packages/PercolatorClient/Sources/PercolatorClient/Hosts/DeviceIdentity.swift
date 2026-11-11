import CryptoKit
import Foundation

/// Permanent: retrying can't fix any of them (a connect stops on one; the host reads `.deviceKeyUnusable`). Only the
/// person's explicit `DeviceIdentity.reset()` (which unpairs every host) gets past them.
public enum DeviceIdentityError: PermanentConnectError, Equatable {
    /// The stored key isn't a Curve25519 key. Never replaced: a new key would unpair this device from every host.
    case corruptKey
    /// The record says this install made a key, but the secret store has none (wrong or missing keychain access
    /// group, a restored backup): never replaced by a new one, which would unpair every host.
    case keyMissing
    /// The stored key isn't the one the record names (or the record is malformed).
    case keyMismatch
}

/// This install's Noise static key, created on first use and kept in the `SecretStore`.
///
/// With a `record` (iOS: a file in the App Group, ADR 0002) the key's public half is written there once the key is
/// stored, and a key missing or different from it later throws instead of being minted again.
public actor DeviceIdentity {
    static let account = "device-key"
    private let secrets: any SecretStore
    private let record: URL?
    private var cached: Curve25519.KeyAgreement.PrivateKey?

    public init(secrets: any SecretStore, record: URL? = nil) {
        self.secrets = secrets
        self.record = record
    }

    /// Actor isolation serializes callers on this instance; across instances (or processes) the insert-if-absent
    /// decides, and the loser adopts the stored key. Nothing is cached until the key is stored (and recorded).
    public func privateKey() throws -> Curve25519.KeyAgreement.PrivateKey {
        if let cached { return cached }
        let recorded = try readRecord()
        var stored = try secrets.get(Self.account)
        if stored == nil {
            guard recorded == nil else { throw DeviceIdentityError.keyMissing }
            let fresh = Curve25519.KeyAgreement.PrivateKey()
            if try secrets.setIfAbsent(fresh.rawRepresentation, for: Self.account) {
                try writeRecord(fresh)
                cached = fresh
                return fresh
            }
            stored = try secrets.get(Self.account)
        }
        guard let stored, let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: stored) else {
            throw DeviceIdentityError.corruptKey
        }
        if let recorded {
            guard recorded == key.publicKey.rawRepresentation else { throw DeviceIdentityError.keyMismatch }
        } else {
            // A key from before the record (or whose record was lost on its own): recorded now.
            try writeRecord(key)
        }
        cached = key
        return key
    }

    /// Drops the stored key and its record so the next `privateKey()` makes a new one. Unpairs this device from every
    /// host: only for the person's explicit choice (the way out of `keyMissing`/`keyMismatch`/`corruptKey`).
    public func reset() throws {
        cached = nil
        try secrets.delete(Self.account)
        if let record, FileManager.default.fileExists(atPath: record.path) {
            try FileManager.default.removeItem(at: record)
        }
    }

    /// The recorded public key; nil without a record file. A malformed one is a mismatch (never overwritten).
    private func readRecord() throws -> Data? {
        guard let record else { return nil }
        let data: Data
        do { data = try Data(contentsOf: record) } catch {
            if PrivateFile.isMissing(error) { return nil }
            throw error
        }
        guard data.count == 32 else { throw DeviceIdentityError.keyMismatch }
        return data
    }

    private func writeRecord(_ key: Curve25519.KeyAgreement.PrivateKey) throws {
        guard let record else { return }
        try FileManager.default.createDirectory(
            at: record.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try PrivateFile.write(key.publicKey.rawRepresentation, to: record)
    }
}
