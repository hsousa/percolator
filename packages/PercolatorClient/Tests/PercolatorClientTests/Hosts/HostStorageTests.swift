import Foundation
import Security
import Testing
@testable import PercolatorClient

/// Where an iOS client (and its extensions) keeps the host registry and device identity (ADR 0002, #428).
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostStorageTests {
    @Test func appGroupPutsRegistryAndRecordInTheContainer() throws {
        let container = HostFixtures.directory()
        defer { try? FileManager.default.removeItem(at: container) }
        let storage = try HostStorage.appGroup(
            "group.test", keychainAccessGroup: "TEAM.group.test", container: { $0 == "group.test" ? container : nil }
        )
        #expect(storage.registryFile == container.appending(path: "Percolator/hosts.json"))
        #expect(storage.identityRecord == container.appending(path: "Percolator/device-key.pub"))
        let keychain = try #require(storage.secrets as? KeychainSecretStore)
        #expect(keychain.accessGroup == "TEAM.group.test")
    }

    /// No container (the App Group entitlement is missing): never a fallback location, which would start a second
    /// registry and identity.
    @Test func missingContainerThrows() {
        #expect(throws: HostStorageError.appGroupUnavailable("group.none")) {
            try HostStorage.appGroup("group.none", keychainAccessGroup: "TEAM.group.none", container: { _ in nil })
        }
    }

    /// The registry made from an injected location reads and writes there.
    @Test func registryAndIdentityUseTheInjectedLocation() async throws {
        let container = HostFixtures.directory()
        defer { try? FileManager.default.removeItem(at: container) }
        let secrets = InMemorySecretStore()
        let storage = HostStorage(registryFile: container.appending(path: "x/hosts.json"), identityRecord: container.appending(path: "x/key.pub"), secrets: secrets)
        let registry = storage.makeRegistry()
        let host = try registry.add(name: "A", url: HostFixtures.url("a"))
        #expect(FileManager.default.fileExists(atPath: container.appending(path: "x/hosts.json").path))
        #expect(storage.makeRegistry().host(host.id) == host)
        let key = try await storage.makeIdentity().privateKey()
        #expect(try Data(contentsOf: container.appending(path: "x/key.pub")) == key.publicKey.rawRepresentation)
    }

    @Test func keychainQueryCarriesTheAccessGroupOnlyWhenSet() {
        let shared = KeychainSecretStore(service: "svc", accessGroup: "TEAM.group.test").query("acct")
        #expect(shared[kSecAttrAccessGroup as String] as? String == "TEAM.group.test")
        #expect(shared[kSecUseDataProtectionKeychain as String] as? Bool == true)
        #expect(shared[kSecAttrSynchronizable as String] as? Bool == false)
        let plain = KeychainSecretStore(service: "svc").query("acct")
        #expect(plain[kSecAttrAccessGroup as String] == nil)
        #expect(plain[kSecUseDataProtectionKeychain as String] == nil)
    }

    /// An access group this process isn't entitled to (the unsigned test runner): every call throws, so the identity
    /// throws instead of minting a key somewhere else.
    @Test func unentitledAccessGroupThrowsAndIdentityMintsNothing() async throws {
        let store = KeychainSecretStore(service: "dev.percolator.tests.\(UUID().uuidString)", accessGroup: "NOTEAM.group.percolator.tests")
        defer { try? store.delete("device-key") }
        #expect(throws: KeychainSecretStore.Failure.self) { try store.get("device-key") }
        await #expect(throws: KeychainSecretStore.Failure.self) { try await DeviceIdentity(secrets: store).privateKey() }
    }
}
