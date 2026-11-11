import Foundation

public enum HostStorageError: Error, Equatable {
    /// The App Group's container isn't available (missing entitlement or a wrong id). Never replaced by another
    /// location: that would start a second registry and device identity.
    case appGroupUnavailable(String)
}

/// Where a client keeps its host registry (`hosts.json`), device-key record and secrets. The Mac passes its home and
/// default keychain; iOS uses `appGroup`, shared with its extensions (ADR 0002).
public struct HostStorage: Sendable {
    public let registryFile: URL
    /// See `DeviceIdentity`; nil = no record (the Mac).
    public let identityRecord: URL?
    public let secrets: any SecretStore

    public init(registryFile: URL, identityRecord: URL? = nil, secrets: any SecretStore) {
        self.registryFile = registryFile
        self.identityRecord = identityRecord
        self.secrets = secrets
    }

    /// `<container>/Percolator/{hosts.json,device-key.pub}` in the App Group `group`, secrets in the keychain access
    /// group `keychainAccessGroup` (team-prefixed). Throws when the container isn't available.
    public static func appGroup(
        _ group: String, keychainAccessGroup: String, service: String = "com.butitworks.percolator.hosts",
        container: (String) -> URL? = { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    ) throws -> HostStorage {
        guard let root = container(group) else { throw HostStorageError.appGroupUnavailable(group) }
        let directory = root.appending(path: "Percolator", directoryHint: .isDirectory)
        return HostStorage(
            registryFile: directory.appending(path: "hosts.json"),
            identityRecord: directory.appending(path: "device-key.pub"),
            secrets: KeychainSecretStore(service: service, accessGroup: keychainAccessGroup)
        )
    }

    @MainActor
    public func makeRegistry() -> HostRegistry { HostRegistry(file: registryFile, secrets: secrets) }

    public func makeIdentity() -> DeviceIdentity { DeviceIdentity(secrets: secrets, record: identityRecord) }
}
