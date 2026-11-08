import Foundation
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct SecretStoreTests {
    @Test func inMemoryRoundTrip() throws {
        let store = InMemorySecretStore()
        #expect(try store.get("a") == nil)
        try store.set(Data("x".utf8), for: "a")
        #expect(try store.get("a") == Data("x".utf8))
        try store.set(Data("y".utf8), for: "a")
        #expect(try store.get("a") == Data("y".utf8))
        try store.delete("a")
        #expect(try store.get("a") == nil)
        #expect(try store.setIfAbsent(Data("z".utf8), for: "a"))
        #expect(try !store.setIfAbsent(Data("w".utf8), for: "a"))
        #expect(try store.get("a") == Data("z".utf8))
        try store.delete("a")
        try store.delete("a") // deleting a missing item is not an error
    }

    @Test func keychainRoundTrip() throws {
        let store = KeychainSecretStore(service: "dev.percolator.tests.\(UUID().uuidString)")
        defer { try? store.delete("acct") }
        #expect(try store.get("acct") == nil)
        try store.set(Data("one".utf8), for: "acct")
        #expect(try store.get("acct") == Data("one".utf8))
        try store.set(Data("two".utf8), for: "acct")
        #expect(try store.get("acct") == Data("two".utf8))
        try store.delete("acct")
        #expect(try store.get("acct") == nil)
        try store.delete("acct")
        #expect(try store.setIfAbsent(Data("a".utf8), for: "acct"))
        #expect(try !store.setIfAbsent(Data("b".utf8), for: "acct"))
        #expect(try store.get("acct") == Data("a".utf8))
    }
}
