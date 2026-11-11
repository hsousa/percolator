import CryptoKit
import Foundation
import Testing
@testable import PercolatorClient

/// The App Group record of the device key's public half (#428): a key that went missing from the keychain (wrong or
/// missing access group, a restored backup) is never replaced silently, which would unpair every host.
@Suite(.timeLimit(.minutes(1))) struct DeviceIdentityRecordTests {
    private func recordFile() -> URL {
        HostFixtures.directory().appending(path: "device-key.pub")
    }

    private func cleanUp(_ record: URL) {
        try? FileManager.default.removeItem(at: record.deletingLastPathComponent())
    }

    @Test func firstKeyWritesTheRecordAndLaterLoadsReuseIt() async throws {
        let record = recordFile()
        defer { cleanUp(record) }
        let secrets = InMemorySecretStore()
        let first = try await DeviceIdentity(secrets: secrets, record: record).privateKey()
        #expect(try Data(contentsOf: record) == first.publicKey.rawRepresentation)
        let second = try await DeviceIdentity(secrets: secrets, record: record).privateKey()
        #expect(second.rawRepresentation == first.rawRepresentation)
        #expect(secrets.accounts == ["device-key"])
    }

    /// The record says a key was made; the keychain (another access group, say) has none: throw, mint nothing.
    @Test func recordWithoutAKeyThrowsAndNeverMints() async throws {
        let record = recordFile()
        defer { cleanUp(record) }
        let original = try await DeviceIdentity(secrets: InMemorySecretStore(), record: record).privateKey()
        let elsewhere = InMemorySecretStore()
        let identity = DeviceIdentity(secrets: elsewhere, record: record)
        await #expect(throws: DeviceIdentityError.keyMissing) { try await identity.privateKey() }
        await #expect(throws: DeviceIdentityError.keyMissing) { try await identity.privateKey() }
        #expect(elsewhere.accounts.isEmpty)
        #expect(try Data(contentsOf: record) == original.publicKey.rawRepresentation)
    }

    /// The person's explicit way out of `keyMissing`: a new key (and record) replaces both; nothing else mints one.
    @Test func resetMintsANewKeyAndRecord() async throws {
        let record = recordFile()
        defer { cleanUp(record) }
        let old = try await DeviceIdentity(secrets: InMemorySecretStore(), record: record).privateKey()
        let secrets = InMemorySecretStore()
        let identity = DeviceIdentity(secrets: secrets, record: record)
        await #expect(throws: DeviceIdentityError.keyMissing) { try await identity.privateKey() }
        try await identity.reset()
        let fresh = try await identity.privateKey()
        #expect(fresh.rawRepresentation != old.rawRepresentation)
        #expect(try Data(contentsOf: record) == fresh.publicKey.rawRepresentation)
        #expect(try await DeviceIdentity(secrets: secrets, record: record).privateKey().rawRepresentation == fresh.rawRepresentation)
    }

    /// Both failures are the person's to resolve: a store stops retrying on them.
    @MainActor @Test func recordFailuresArePermanent() {
        #expect((DeviceIdentityError.keyMissing as any Error) is any PermanentConnectError)
        #expect((DeviceIdentityError.keyMismatch as any Error) is any PermanentConnectError)
        #expect(HostConnection.status(for: DeviceIdentityError.keyMissing) == .deviceKeyUnusable)
        #expect(HostConnection.status(for: DeviceIdentityError.keyMismatch) == .deviceKeyUnusable)
    }

    @Test func keyNotMatchingTheRecordThrows() async throws {
        let record = recordFile()
        defer { cleanUp(record) }
        _ = try await DeviceIdentity(secrets: InMemorySecretStore(), record: record).privateKey()
        let other = InMemorySecretStore()
        try other.set(Curve25519.KeyAgreement.PrivateKey().rawRepresentation, for: "device-key")
        await #expect(throws: DeviceIdentityError.keyMismatch) { try await DeviceIdentity(secrets: other, record: record).privateKey() }
    }

    @Test func malformedRecordThrows() async throws {
        let record = recordFile()
        defer { cleanUp(record) }
        try FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("short".utf8).write(to: record)
        let secrets = InMemorySecretStore()
        await #expect(throws: DeviceIdentityError.keyMismatch) { try await DeviceIdentity(secrets: secrets, record: record).privateKey() }
        #expect(secrets.accounts.isEmpty)
    }

    /// A key stored before the record existed (or a record lost on its own) is adopted, and recorded.
    @Test func existingKeyWithoutARecordIsRecorded() async throws {
        let record = recordFile()
        defer { cleanUp(record) }
        let secrets = InMemorySecretStore()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try secrets.set(key.rawRepresentation, for: "device-key")
        let loaded = try await DeviceIdentity(secrets: secrets, record: record).privateKey()
        #expect(loaded.rawRepresentation == key.rawRepresentation)
        #expect(try Data(contentsOf: record) == key.publicKey.rawRepresentation)
    }

    /// The keychain refused the new key: no record is written (else the next launch would be locked out for nothing).
    @Test func failedKeyStoreWritesNoRecord() async throws {
        let record = recordFile()
        defer { cleanUp(record) }
        let secrets = FlakySecretStore()
        let identity = DeviceIdentity(secrets: secrets, record: record)
        await #expect(throws: FlakySecretStore.Failure.self) { try await identity.privateKey() }
        #expect(!FileManager.default.fileExists(atPath: record.path))
        secrets.allowWrites()
        let key = try await identity.privateKey()
        #expect(try Data(contentsOf: record) == key.publicKey.rawRepresentation)
    }

    /// A record that can't be read (not a missing file) throws: nothing is minted.
    @Test func unreadableRecordThrowsAndMintsNothing() async throws {
        let record = recordFile()
        defer { cleanUp(record) }
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true) // a directory, not a file
        let secrets = InMemorySecretStore()
        await #expect(throws: (any Error).self) { try await DeviceIdentity(secrets: secrets, record: record).privateKey() }
        #expect(secrets.accounts.isEmpty)
    }

    /// A broken layout (a file where the record's directory should be) is not "no record": nothing is minted.
    @Test func recordPathThroughAFileThrowsAndMintsNothing() async throws {
        let directory = HostFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blocker = directory.appending(path: "Percolator")
        try Data().write(to: blocker)
        let secrets = InMemorySecretStore()
        await #expect(throws: (any Error).self) {
            try await DeviceIdentity(secrets: secrets, record: blocker.appending(path: "device-key.pub")).privateKey()
        }
        #expect(secrets.accounts.isEmpty)
    }

    /// The record can't be written: the key stays stored but isn't handed out until it is recorded.
    @Test func unwritableRecordThrowsThenRecordsOnRetry() async throws {
        let directory = HostFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { _ = try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path) // readable, not writable
        let record = directory.appending(path: "device-key.pub")
        let secrets = InMemorySecretStore()
        let identity = DeviceIdentity(secrets: secrets, record: record)
        await #expect(throws: (any Error).self) { try await identity.privateKey() }
        let stored = try #require(try secrets.get("device-key"))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let key = try await identity.privateKey()
        #expect(key.rawRepresentation == stored)
        #expect(try Data(contentsOf: record) == key.publicKey.rawRepresentation)
    }
}
