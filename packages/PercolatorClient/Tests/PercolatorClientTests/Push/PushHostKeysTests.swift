import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct PushHostKeysTests {
    static func counter() -> (random: @Sendable () -> Data, made: @Sendable () -> Int) {
        let count = Mutex(0)
        return ({ count.withLock { $0 += 1; return Data(repeating: UInt8($0), count: 32) } }, { count.withLock { $0 } })
    }

    @Test func aKeyIsMadeOnceAndReused() throws {
        let secrets = InMemorySecretStore()
        let (random, made) = Self.counter()
        let keys = PushHostKeys(secrets: secrets, random: random)
        #expect(try keys.existing(for: "h1") == nil)
        let first = try keys.key(for: "h1")
        #expect(first.count == 32)
        #expect(try keys.key(for: "h1") == first)
        #expect(try keys.key(for: "h2") != first)
        #expect(secrets.accounts == ["push.key.h1", "push.key.h2"])
        #expect(made() == 3)
    }

    @Test func aStoredKeyOfTheWrongLengthIsReplaced() throws {
        let secrets = InMemorySecretStore()
        try secrets.set(Data([1, 2, 3]), for: PushHostKeys.account("h1"))
        let keys = PushHostKeys(secrets: secrets)
        #expect(try keys.existing(for: "h1") == nil)
        let key = try keys.key(for: "h1")
        #expect(key.count == 32)
        #expect(try secrets.get(PushHostKeys.account("h1")) == key)
    }

    /// Another writer stored a key between the read and the add: that key stands.
    @Test func aKeyStoredMeanwhileWins() throws {
        let theirs = Data(repeating: 9, count: 32)
        let keys = PushHostKeys(secrets: RacingStore(theirs: theirs))
        #expect(try keys.key(for: "h1") == theirs)
    }

    @Test func theRealRandomKeyIs32Bytes() {
        let a = PushHostKeys.randomKey()
        #expect(a.count == PushRelay.keyLength)
        #expect(a != PushHostKeys.randomKey())
    }

    @Test func removingAHostDeletesItsKey() throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let host = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let other = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let keys = PushHostKeys(secrets: harness.secrets)
        _ = try keys.key(for: host.id)
        let kept = try keys.key(for: other.id)
        try harness.registry.remove(host.id)
        #expect(try keys.existing(for: host.id) == nil)
        #expect(try keys.existing(for: other.id) == kept)
    }

    @Test func removingAHostWhoseHeadersCantBeDeletedStillDropsItsKey() throws {
        let secrets = FailingDeleteStore(failing: "headers.")
        let harness = HostsStoreTests.Harness(secrets: secrets)
        defer { harness.cleanUp() }
        let host = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let keys = PushHostKeys(secrets: secrets)
        _ = try keys.key(for: host.id)
        #expect(throws: (any Error).self) { try harness.registry.remove(host.id) }
        #expect(try keys.existing(for: host.id) == nil)
        #expect(harness.registry.host(host.id) == nil)
    }
}

/// Reads nothing until the first add, which finds `theirs` already stored.
final class RacingStore: SecretStore {
    let inner = InMemorySecretStore()
    let theirs: Data

    init(theirs: Data) { self.theirs = theirs }

    func get(_ account: String) throws -> Data? { try inner.get(account) }
    func set(_ data: Data, for account: String) throws { try inner.set(data, for: account) }
    func setIfAbsent(_ data: Data, for account: String) throws -> Bool {
        try inner.set(theirs, for: account)
        return false
    }
    func delete(_ account: String) throws { try inner.delete(account) }
}

/// Deletes fail for accounts with `failing` as a prefix.
final class FailingDeleteStore: SecretStore {
    struct Refused: Error {}
    let inner = InMemorySecretStore()
    let failing: String

    init(failing: String) { self.failing = failing }

    func get(_ account: String) throws -> Data? { try inner.get(account) }
    func set(_ data: Data, for account: String) throws { try inner.set(data, for: account) }
    func setIfAbsent(_ data: Data, for account: String) throws -> Bool { try inner.setIfAbsent(data, for: account) }
    func delete(_ account: String) throws {
        if account.hasPrefix(failing) { throw Refused() }
        try inner.delete(account)
    }
}

/// A keychain that stores nothing.
final class RefusingStore: SecretStore {
    struct Refused: Error {}
    func get(_ account: String) throws -> Data? { nil }
    func set(_ data: Data, for account: String) throws { throw Refused() }
    func setIfAbsent(_ data: Data, for account: String) throws -> Bool { throw Refused() }
    func delete(_ account: String) throws {}
}
