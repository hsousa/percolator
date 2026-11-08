import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DeviceIdentityTests {
    @Test func createsOnceAndIsStableAcrossLoads() async throws {
        let secrets = InMemorySecretStore()
        let first = try await DeviceIdentity(secrets: secrets).privateKey()
        let second = try await DeviceIdentity(secrets: secrets).privateKey()
        #expect(first.rawRepresentation == second.rawRepresentation)
        #expect(try secrets.get("device-key") == first.rawRepresentation)
    }

    @Test func corruptStoredValueThrowsAndIsKept() async throws {
        let secrets = InMemorySecretStore()
        try secrets.set(Data("short".utf8), for: "device-key")
        let identity = DeviceIdentity(secrets: secrets)
        await #expect(throws: DeviceIdentityError.self) { try await identity.privateKey() }
        #expect(try secrets.get("device-key") == Data("short".utf8))
    }

    @Test func concurrentFirstCallsYieldOneKey() async throws {
        let identity = DeviceIdentity(secrets: InMemorySecretStore())
        let keys = try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<20 { group.addTask { try await identity.privateKey().rawRepresentation } }
            return try await group.reduce(into: Set<Data>()) { $0.insert($1) }
        }
        #expect(keys.count == 1)
    }

    @Test func losingTheCreationRaceAdoptsTheWinnersKey() async throws {
        let secrets = RacingSecretStore()
        let key = try await DeviceIdentity(secrets: secrets).privateKey()
        #expect(key.rawRepresentation == secrets.rival.rawRepresentation)
        #expect(try await DeviceIdentity(secrets: secrets).privateKey().rawRepresentation == key.rawRepresentation)
    }

    @Test func twoInstancesOnOneStoreAgree() async throws {
        let secrets = InMemorySecretStore()
        let keys = try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<10 { group.addTask { try await DeviceIdentity(secrets: secrets).privateKey().rawRepresentation } }
            return try await group.reduce(into: Set<Data>()) { $0.insert($1) }
        }
        #expect(keys.count == 1)
    }

    @Test func failedStoreAfterGenerationCachesNothingAndRetries() async throws {
        let secrets = FlakySecretStore()
        let identity = DeviceIdentity(secrets: secrets)
        await #expect(throws: FlakySecretStore.Failure.self) { try await identity.privateKey() }
        #expect(try secrets.get("device-key") == nil)
        secrets.allowWrites()
        let key = try await identity.privateKey()
        #expect(try secrets.get("device-key") == key.rawRepresentation)
    }

    @Test func storeFailurePropagates() async {
        let identity = DeviceIdentity(secrets: FailingSecretStore())
        await #expect(throws: FailingSecretStore.Failure.self) { try await identity.privateKey() }
    }
}

struct FailingSecretStore: SecretStore {
    struct Failure: Error {}
    func get(_ account: String) throws -> Data? { throw Failure() }
    func set(_ data: Data, for account: String) throws { throw Failure() }
    func setIfAbsent(_ data: Data, for account: String) throws -> Bool { throw Failure() }
    func delete(_ account: String) throws { throw Failure() }
}

/// `get` reports nothing, but another instance stores its key first: the store's first `get` plants `rival`.
final class RacingSecretStore: SecretStore {
    let rival = Curve25519.KeyAgreement.PrivateKey()
    private let inner = InMemorySecretStore()
    private let raced = Mutex(false)
    func get(_ account: String) throws -> Data? {
        let first = raced.withLock { value in defer { value = true }; return !value }
        if first {
            try inner.set(rival.rawRepresentation, for: account)
            return nil
        }
        return try inner.get(account)
    }
    func set(_ data: Data, for account: String) throws { try inner.set(data, for: account) }
    func setIfAbsent(_ data: Data, for account: String) throws -> Bool { try inner.setIfAbsent(data, for: account) }
    func delete(_ account: String) throws { try inner.delete(account) }
}

/// Insertion fails until `allowWrites` is set.
final class FlakySecretStore: SecretStore {
    struct Failure: Error {}
    private let inner = InMemorySecretStore()
    private let allowed = Mutex(false)
    func allowWrites() { allowed.withLock { $0 = true } }
    func get(_ account: String) throws -> Data? { try inner.get(account) }
    func set(_ data: Data, for account: String) throws {
        guard allowed.withLock({ $0 }) else { throw Failure() }
        try inner.set(data, for: account)
    }
    func setIfAbsent(_ data: Data, for account: String) throws -> Bool {
        guard allowed.withLock({ $0 }) else { throw Failure() }
        return try inner.setIfAbsent(data, for: account)
    }
    func delete(_ account: String) throws { try inner.delete(account) }
}
