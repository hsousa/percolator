import Foundation
import PercolatorProtocol

/// The environment variables that point a `claude` process at an account's login and config directory.
enum AccountEnvironment {
    static let credentialVariable = "CLAUDE_SECURESTORAGE_CONFIG_DIR"
    static let configVariable = "CLAUDE_CONFIG_DIR"

    /// `[:]` for nil or the default account (the person's own `~/.claude` login); both variables for a known account.
    static func overlay(for id: AccountID?, store: AccountStore) async throws -> [String: String] {
        guard let id, id != Account.defaultID else { return [:] }
        guard await store.account(id) != nil else {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id) no longer exists.")
        }
        let config = try await store.ensureConfigDir(id)
        return [
            credentialVariable: await store.credentialDirectory(id).path,
            configVariable: config.path,
        ]
    }

    /// Drops inherited values of the two variables that point under `accountsRoot`, so a daemon started from an
    /// account's terminal doesn't run every default-account agent under that account.
    static func clearingInherited(_ environment: [String: String], accountsRoot: URL) -> [String: String] {
        let prefix = accountsRoot.standardizedFileURL.path.hasSuffix("/")
            ? accountsRoot.standardizedFileURL.path : accountsRoot.standardizedFileURL.path + "/"
        var result = environment
        for name in [credentialVariable, configVariable] {
            guard let value = result[name] else { continue }
            let path = URL(fileURLWithPath: value).standardizedFileURL.path
            if path.hasPrefix(prefix) || path + "/" == prefix { result[name] = nil }
        }
        return result
    }
}
