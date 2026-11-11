import Foundation
import Security
import Synchronization

/// Small secrets (the device key, a host's header secrets) addressed by an account string.
public protocol SecretStore: Sendable {
    func get(_ account: String) throws -> Data?
    func set(_ data: Data, for account: String) throws
    /// Stores only when nothing is there yet; false (nothing changed) when an item already exists.
    func setIfAbsent(_ data: Data, for account: String) throws -> Bool
    /// Deleting a missing item is not an error.
    func delete(_ account: String) throws
}

/// Generic-password items under one service. Never synchronized to iCloud, readable after the first unlock, this
/// device only. With an `accessGroup` (iOS: shared with the app's extensions, ADR 0002) the items live in that group of
/// the data-protection keychain; a process not entitled to it gets errors (never another group's items).
public struct KeychainSecretStore: SecretStore {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var status: OSStatus
        public var description: String {
            "Keychain error \(status): \((SecCopyErrorMessageString(status, nil) as String?) ?? "unknown")"
        }
    }

    public let service: String
    /// The keychain access group (team-prefixed); nil = the process's default (the Mac's items, unchanged).
    public let accessGroup: String?

    public init(service: String = "com.butitworks.percolator.hosts", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    func query(_ account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
            query[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue
        }
        return query
    }

    public func get(_ account: String) throws -> Data? {
        var request = query(account)
        request[kSecReturnData as String] = kCFBooleanTrue
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw Failure(status: status)
        }
    }

    public func set(_ data: Data, for account: String) throws {
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        switch update {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var item = query(account)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else { throw Failure(status: status) }
        default:
            throw Failure(status: update)
        }
    }

    public func setIfAbsent(_ data: Data, for account: String) throws -> Bool {
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        switch status {
        case errSecSuccess: return true
        case errSecDuplicateItem: return false
        default: throw Failure(status: status)
        }
    }

    public func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// For tests and previews.
public final class InMemorySecretStore: SecretStore {
    private let items = Mutex<[String: Data]>([:])

    public init() {}

    /// The accounts currently stored, sorted.
    public var accounts: [String] { items.withLock { $0.keys.sorted() } }

    public func get(_ account: String) throws -> Data? { items.withLock { $0[account] } }
    public func set(_ data: Data, for account: String) throws { items.withLock { $0[account] = data } }
    public func setIfAbsent(_ data: Data, for account: String) throws -> Bool {
        items.withLock { items in
            guard items[account] == nil else { return false }
            items[account] = data
            return true
        }
    }

    public func delete(_ account: String) throws { _ = items.withLock { $0.removeValue(forKey: account) } }
}
