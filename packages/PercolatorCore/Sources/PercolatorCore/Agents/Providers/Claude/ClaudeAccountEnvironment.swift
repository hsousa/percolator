import Foundation
import PercolatorProtocol

/// The environment variables that point a `claude` process at an account's login and config directory.
enum AccountEnvironment {
    static let credentialVariable = "CLAUDE_SECURESTORAGE_CONFIG_DIR"
    static let configVariable = "CLAUDE_CONFIG_DIR"

    /// Both variables: a known account's directories; nil or a System id: the Percolator-owned System home
    /// (`<accounts>/claude/default`, ADR 0054), never the person's own `~/.claude`. `accountUnavailable` for an account
    /// the store no longer has or another provider's System id.
    static func overlay(for id: AccountID?, store: AccountStore) async throws -> [String: String] {
        guard let id, !Account.isSystem(id) else {
            if let id, let other = Account.systemProvider(of: id), other != .claude {
                throw ProtocolError(code: .accountUnavailable, message: "Account \(id) isn't a Claude account.")
            }
            let config = try await store.ensureSystemHome(.claude)
            return [credentialVariable: await store.systemDirectory(.claude).path, configVariable: config.path]
        }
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
