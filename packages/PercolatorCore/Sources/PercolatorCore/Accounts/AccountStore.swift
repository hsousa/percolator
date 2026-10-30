import Foundation
import OSLog
import PercolatorProtocol

/// The registry of extra Claude accounts (`<home>/accounts/accounts.json`) and their per-account directories:
/// `claude/<id>` holds the login (credential directory), `claude/<id>/config` is a `CLAUDE_CONFIG_DIR` that shares
/// everything but the login with the person's own `~/.claude`.
/// The default account is the person's own `~/.claude` login and is never stored here.
actor AccountStore {
    /// Never linked into an account's config directory: they hold the login and its refresh lock.
    static let neverShared = [".credentials.json", ".oauth_refresh.lock"]
    private static let schemaVersion = 1
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "accounts")

    private struct File: Codable {
        var version: Int
        var accounts: [Account]
        /// Ids of removed accounts, never handed out again: sessions and projects may still pin them. Optional on disk
        /// (files written before it existed decode as empty).
        var retiredIDs: [AccountID]
        /// The host-wide default account (#142); absent is the Default account, never stored as `"default"`.
        var defaultAccountID: AccountID?

        init(version: Int, accounts: [Account], retiredIDs: [AccountID], defaultAccountID: AccountID?) {
            self.version = version
            self.accounts = accounts
            self.retiredIDs = retiredIDs
            self.defaultAccountID = defaultAccountID
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            accounts = try container.decode([Account].self, forKey: .accounts)
            retiredIDs = try container.decodeIfPresent([AccountID].self, forKey: .retiredIDs) ?? []
            defaultAccountID = try container.decodeIfPresent(AccountID.self, forKey: .defaultAccountID)
        }
    }

    private let root: URL
    private let sharedClaudeDirectory: URL
    private let sharedClaudeJSON: URL
    private let now: @Sendable () -> Date
    private var accounts: [Account] = []
    private var retiredIDs: Set<AccountID> = []
    /// The account new sessions use when neither the request nor the project names one; nil is the Default account.
    /// Loaded as stored even when it names no loaded account: that dangling value fails `session.create` with
    /// `accountUnavailable` (never falls back) until it is changed.
    private(set) var defaultAccountID: AccountID?
    /// Bumped by every change to `accounts` or `defaultAccountID` (load, create, rename, update, remove, setDefault); see
    /// `listing()`.
    private var revision: UInt64 = 0

    init(root: URL, sharedClaudeDirectory: URL, sharedClaudeJSON: URL, now: @Sendable @escaping () -> Date = Date.init) {
        self.root = root
        self.sharedClaudeDirectory = sharedClaudeDirectory
        self.sharedClaudeJSON = sharedClaudeJSON
        self.now = now
    }

    private var file: URL { root.appending(path: "accounts.json") }

    /// Missing file is an empty registry; an unreadable one, or one written by a newer version, also loads empty (logged).
    func load() throws {
        accounts = []
        retiredIDs = []
        defaultAccountID = nil
        revision += 1
        guard let data = try? Data(contentsOf: file) else { return }
        do {
            let decoded = try PercolatorJSON.decoder().decode(File.self, from: data)
            guard decoded.version <= Self.schemaVersion else {
                Self.logger.error("accounts.json is version \(decoded.version), newer than \(Self.schemaVersion); ignoring it")
                return
            }
            accounts = decoded.accounts.filter { PercolatorPaths.isSafeFileName($0.id) && $0.id != Account.defaultID }
            retiredIDs = Set(decoded.retiredIDs)
            defaultAccountID = decoded.defaultAccountID == Account.defaultID ? nil : decoded.defaultAccountID
        } catch {
            Self.logger.error("accounts.json is unreadable: \(String(describing: error), privacy: .public)")
        }
    }

    func list() -> [Account] { accounts }

    /// The list and default with their revision, read in one actor turn: publish through this (`StateStore.setAccounts`)
    /// so a list read before a later change can't overwrite the newer one when it arrives late.
    func listing() -> (accounts: [Account], defaultAccountID: AccountID?, revision: UInt64) {
        (accounts, defaultAccountID, revision)
    }

    /// Sets the host-wide default and returns what is stored: nil or `"default"` clear it (the Default account), any
    /// other id must be registered (`accountUnavailable` otherwise, leaving the stored value). Setting the stored value
    /// again writes nothing and keeps the revision.
    @discardableResult
    func setDefault(_ id: AccountID?) throws -> AccountID? {
        let value = id == Account.defaultID ? nil : id
        if let value, !accounts.contains(where: { $0.id == value }) {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(value) doesn't exist.")
        }
        let before = defaultAccountID
        guard value != before else { return value }  // Unchanged: no write, no new revision.
        defaultAccountID = value
        do { try save() } catch {
            defaultAccountID = before
            throw error
        }
        revision += 1
        return value
    }

    func account(_ id: AccountID) -> Account? { accounts.first { $0.id == id } }

    /// The id is the label's slug, suffixed `-2`, `-3`… past any current or removed account's id.
    func create(label: String) throws -> Account {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        try checkLabel(label, excluding: nil)
        var base = String(Slug.make(label, fallback: "account").prefix(64))
        while base.hasSuffix("-") { base.removeLast() }
        if base.isEmpty { base = "account" }
        var id = base
        var suffix = 2
        while id == Account.defaultID || retiredIDs.contains(id) || accounts.contains(where: { $0.id == id }) {
            id = "\(base)-\(suffix)"
            suffix += 1
        }
        let account = Account(id: id, label: label, createdAt: now())
        accounts.append(account)
        do {
            _ = try ensureConfigDir(id)
            try save()
        } catch {
            accounts.removeAll { $0.id == id }
            try? FileManager.default.removeItem(at: credentialDirectory(id))
            throw error
        }
        revision += 1
        return account
    }

    func rename(_ id: AccountID, label: String) throws -> Account {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        try checkLabel(label, excluding: id)
        return try update(id) { $0.label = label }
    }

    /// Retires the id for good (see `File.retiredIDs`). The host-wide default goes back to Default if it was this account.
    func remove(_ id: AccountID) throws {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { throw Self.notFound(id) }
        // Directory first: if it can't be deleted the account stays registered (and repairable), never orphaned.
        let directory = credentialDirectory(id)
        if Self.exists(directory) { try FileManager.default.removeItem(at: directory) }
        let removed = accounts.remove(at: index)
        let newlyRetired = retiredIDs.insert(id).inserted
        let previousDefault = defaultAccountID
        if defaultAccountID == id { defaultAccountID = nil }
        do { try save() } catch {
            accounts.insert(removed, at: index)
            if newlyRetired { retiredIDs.remove(id) }
            defaultAccountID = previousDefault
            throw error
        }
        revision += 1
    }

    func update(_ id: AccountID, _ change: (inout Account) -> Void) throws -> Account {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { throw Self.notFound(id) }
        let before = accounts[index]
        var updated = before
        change(&updated)
        updated.id = before.id
        accounts[index] = updated
        do { try save() } catch {
            accounts[index] = before
            throw error
        }
        revision += 1
        return updated
    }

    func credentialDirectory(_ id: AccountID) -> URL {
        let name = PercolatorPaths.isSafeFileName(id) ? id : "invalid-account-id"
        return root.appending(path: "claude", directoryHint: .isDirectory).appending(path: name, directoryHint: .isDirectory)
    }

    func configDirectory(_ id: AccountID) -> URL {
        credentialDirectory(id).appending(path: "config", directoryHint: .isDirectory)
    }

    /// Idempotent. Seeds `.claude.json` from the shared one without `oauthAccount` (so the account signs in on its own),
    /// links every other entry of the shared directory except the login files, and removes stale links to those.
    @discardableResult
    func ensureConfigDir(_ id: AccountID) throws -> URL {
        guard PercolatorPaths.isSafeFileName(id), accounts.contains(where: { $0.id == id }) else {
            throw ProtocolError(code: .accountUnavailable, message: "No account \(id).")
        }
        let fm = FileManager.default
        let config = configDirectory(id)
        try fm.createDirectory(at: config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let seeded = config.appending(path: ".claude.json")
        if !Self.exists(seeded) {
            try seedClaudeJSON().write(to: seeded, options: .atomic)
        }

        for name in Self.neverShared {
            let url = config.appending(path: name)
            if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil {
                try fm.removeItem(at: url)
            }
        }

        let entries = (try? fm.contentsOfDirectory(atPath: sharedClaudeDirectory.path)) ?? []
        for name in entries where !Self.neverShared.contains(name) && name != ".claude.json" {
            let link = config.appending(path: name)
            if Self.exists(link) { continue }
            try fm.createSymbolicLink(at: link, withDestinationURL: sharedClaudeDirectory.appending(path: name))
        }
        return config
    }

    // MARK: Private

    /// True for anything at the path, including a dangling symlink.
    private static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private func seedClaudeJSON() -> Data {
        let empty = Data("{}".utf8)
        guard let data = try? Data(contentsOf: sharedClaudeJSON),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return empty }
        object.removeValue(forKey: "oauthAccount")
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? empty
    }

    private func checkLabel(_ label: String, excluding id: AccountID?) throws {
        guard !label.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "An account needs a name.") }
        if accounts.contains(where: { $0.id != id && $0.label.caseInsensitiveCompare(label) == .orderedSame })
            || label.caseInsensitiveCompare("default") == .orderedSame {
            throw ProtocolError(code: .accountExists, message: "An account named \"\(label)\" already exists.")
        }
    }

    private static func notFound(_ id: AccountID) -> ProtocolError {
        ProtocolError(code: .notFound, message: "No account \(id).")
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try PercolatorJSON.encoder().encode(File(
            version: Self.schemaVersion, accounts: accounts, retiredIDs: retiredIDs.sorted(), defaultAccountID: defaultAccountID
        ))
        try data.write(to: file, options: .atomic)
    }
}
