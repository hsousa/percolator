import Foundation
import OSLog
import PercolatorProtocol

/// The registry of extra accounts, any provider's (`<home>/accounts/accounts.json`), and their per-account directories:
/// `<provider>/<id>` holds the login (credential directory); for Claude, `claude/<id>/config` is a `CLAUDE_CONFIG_DIR`
/// that shares everything but the login with the person's own `~/.claude`. Account ids are one namespace across providers.
/// A provider's default account is the person's own login (`~/.claude`) and is never stored here.
actor AccountStore {
    /// Its executor (#761): account create, rename, remove and default changes write `accounts.json` and lay out account directories synchronously, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.accounts"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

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
        /// Claude's host-wide default account (#142); absent is the Default account, never stored as `"default"`. Kept
        /// beside `defaultAccountIDs` (always Claude's entry) so a daemon that predates the map still reads it.
        var defaultAccountID: AccountID?
        /// Each provider's host-wide default account (#221), absent entries are that provider's Default account. Omitted
        /// when empty. A value of the wrong type decodes as none.
        var defaultAccountIDs: [ProviderID: AccountID]?

        init(
            version: Int, accounts: [Account], retiredIDs: [AccountID], defaultAccountID: AccountID?,
            defaultAccountIDs: [ProviderID: AccountID]?
        ) {
            self.version = version
            self.accounts = accounts
            self.retiredIDs = retiredIDs
            self.defaultAccountID = defaultAccountID
            self.defaultAccountIDs = defaultAccountIDs
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            accounts = try container.decode([Account].self, forKey: .accounts)
            retiredIDs = try container.decodeIfPresent([AccountID].self, forKey: .retiredIDs) ?? []
            defaultAccountID = try container.decodeIfPresent(AccountID.self, forKey: .defaultAccountID)
            defaultAccountIDs = try? container.decodeIfPresent([ProviderID: AccountID].self, forKey: .defaultAccountIDs)
        }
    }

    private let root: URL
    private let sharedClaudeDirectory: URL
    private let sharedClaudeJSON: URL
    private let sharedCodexDirectory: URL
    private let now: @Sendable () -> Date
    private var accounts: [Account] = []
    private var retiredIDs: Set<AccountID> = []
    /// The account new sessions of each provider use when neither the request nor the project names one; a provider with
    /// no entry uses its Default account.
    /// Loaded as stored even when it names no loaded account: that dangling value fails `session.create` with
    /// `accountUnavailable` (never falls back) until it is changed.
    private(set) var defaultAccountIDs: [ProviderID: AccountID] = [:]
    /// Bumped by every change to `accounts` or `defaultAccountIDs` (load, create, rename, update, remove, setDefault); see
    /// `listing()`.
    private var revision: UInt64 = 0

    init(
        root: URL, sharedClaudeDirectory: URL, sharedClaudeJSON: URL,
        sharedCodexDirectory: URL,
        now: @Sendable @escaping () -> Date = Date.init
    ) {
        self.root = root
        self.sharedClaudeDirectory = sharedClaudeDirectory
        self.sharedClaudeJSON = sharedClaudeJSON
        self.sharedCodexDirectory = sharedCodexDirectory
        self.now = now
    }

    private var file: URL { root.appending(path: "accounts.json") }

    /// Claude's host-wide default (the only one before #221); nil is the Default account.
    var defaultAccountID: AccountID? { defaultAccountIDs[.claude] }

    func defaultAccountID(for provider: ProviderID) -> AccountID? { defaultAccountIDs[provider] }

    /// Missing file is an empty registry; an unreadable one, or one written by a newer version, also loads empty (logged).
    func load() throws {
        accounts = []
        retiredIDs = []
        defaultAccountIDs = [:]
        revision += 1
        guard let data = try? Data(contentsOf: file) else { return }
        do {
            let decoded = try PercolatorJSON.decoder().decode(File.self, from: data)
            guard decoded.version <= Self.schemaVersion else {
                Self.logger.error("accounts.json is version \(decoded.version), newer than \(Self.schemaVersion); ignoring it")
                return
            }
            let usable: (Account) -> Bool = {
                PercolatorPaths.isSafeFileName($0.id) && !Account.isSystem($0.id) && Self.isUsableProvider($0.provider)
            }
            accounts = decoded.accounts.filter(usable)
            // A dropped account's id stays taken: the next save would otherwise erase it and a create could reuse it.
            retiredIDs = Set(decoded.retiredIDs).union(decoded.accounts.filter { !usable($0) }.map(\.id))
            // Stored as is, even naming no loaded account; the legacy key is Claude's when the map has no Claude entry.
            var defaults = (decoded.defaultAccountIDs ?? [:]).filter { $0.value != Account.defaultID }
            if defaults[.claude] == nil, let legacy = decoded.defaultAccountID, legacy != Account.defaultID { defaults[.claude] = legacy }
            defaultAccountIDs = defaults
        } catch {
            Self.logger.error("accounts.json is unreadable: \(String(describing: error), privacy: .public)")
        }
    }

    func list() -> [Account] { Self.listed(accounts) }

    /// Every listing's order: by label, ignoring case (`alpha` before `Zed`), ties by id. `accounts.json` keeps the
    /// order accounts were added in; `StateStore` lists the System accounts before these.
    static func listed(_ accounts: [Account]) -> [Account] {
        accounts.sorted {
            let order = $0.label.localizedCaseInsensitiveCompare($1.label)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// The list and default with their revision, read in one actor turn: publish through this (`StateStore.setAccounts`)
    /// so a list read before a later change can't overwrite the newer one when it arrives late.
    func listing() -> Listing {
        Listing(accounts: Self.listed(accounts), defaultAccountIDs: defaultAccountIDs, revision: revision)
    }

    struct Listing: Sendable {
        var accounts: [Account]
        var defaultAccountIDs: [ProviderID: AccountID]
        var revision: UInt64
        /// Claude's entry.
        var defaultAccountID: AccountID? { defaultAccountIDs[.claude] }
    }

    /// Sets `provider`'s host-wide default and returns what is stored: nil or `"default"` clear that provider's entry
    /// (its Default account), any other id must be registered and belong to `provider` (`accountUnavailable` otherwise,
    /// leaving the stored value). Other providers' entries are untouched. Setting the stored value again writes nothing
    /// and keeps the revision.
    @discardableResult
    func setDefault(_ id: AccountID?, provider: ProviderID = .claude) throws -> AccountID? {
        if let id, let owner = Account.systemProvider(of: id), owner != provider {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id) is not a \(provider) account.")
        }
        let value = id.flatMap { Account.isSystem($0) ? nil : $0 }
        if let value {
            guard let account = accounts.first(where: { $0.id == value }) else {
                throw ProtocolError(code: .accountUnavailable, message: "Account \(value) doesn't exist.")
            }
            guard account.provider == provider.rawValue else {
                throw ProtocolError(code: .accountUnavailable, message: "Account \(value) is not a \(provider) account.")
            }
        }
        let before = defaultAccountIDs
        guard value != before[provider] else { return value }  // Unchanged: no write, no new revision.
        defaultAccountIDs[provider] = value
        do { try save() } catch {
            defaultAccountIDs = before
            throw error
        }
        revision += 1
        return value
    }

    /// nil also while the account is being removed (`beginRemoval`): nothing new (a prompt, a sign-in, a probe, an
    /// overlay) starts under it.
    func account(_ id: AccountID) -> Account? {
        guard !removing.contains(id) else { return nil }
        return accounts.first { $0.id == id }
    }

    /// Ids `beginRemoval` took out of reach until `remove` (or `cancelRemoval`).
    private var removing: Set<AccountID> = []

    /// Takes `id` out of reach (`account(_:)` nil, `ensureConfigDir` refuses) while what runs under it stops, before
    /// `remove` deletes its directory. `notFound` for an unknown id.
    func beginRemoval(_ id: AccountID) throws {
        guard accounts.contains(where: { $0.id == id }) else { throw Self.notFound(id) }
        removing.insert(id)
    }

    /// Puts back an account whose removal failed.
    func cancelRemoval(_ id: AccountID) {
        removing.remove(id)
    }

    /// The id is the label's slug, suffixed `-2`, `-3`… past any current or removed account's id (any provider's).
    /// `invalidRequest` for a provider that isn't a safe directory name.
    func create(label: String, provider: ProviderID = .claude) throws -> Account {
        guard Self.isUsableProvider(provider.rawValue) else {
            throw ProtocolError(code: .invalidRequest, message: "Invalid provider \(provider).")
        }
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
        let account = Account(id: id, provider: provider.rawValue, label: label, createdAt: now())
        accounts.append(account)
        do {
            _ = try ensureConfigDir(id)
            try save()
        } catch {
            // Directory first: with the account gone from the list `credentialDirectory` would name Claude's folder.
            let directory = credentialDirectory(id)
            accounts.removeAll { $0.id == id }
            try? FileManager.default.removeItem(at: directory)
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
        removing.remove(id)
        let newlyRetired = retiredIDs.insert(id).inserted
        let previousDefaults = defaultAccountIDs
        defaultAccountIDs = defaultAccountIDs.filter { $0.value != id }
        do { try save() } catch {
            accounts.insert(removed, at: index)
            if newlyRetired { retiredIDs.remove(id) }
            defaultAccountIDs = previousDefaults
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
        updated.provider = before.provider
        accounts[index] = updated
        do { try save() } catch {
            accounts[index] = before
            throw error
        }
        revision += 1
        return updated
    }

    /// `<root>/<provider>/<id>`, the provider being the account's own (Claude's for an unknown id).
    func credentialDirectory(_ id: AccountID) -> URL {
        let name = PercolatorPaths.isSafeFileName(id) ? id : "invalid-account-id"
        let provider = accounts.first { $0.id == id }.map(\.provider).flatMap { Self.isUsableProvider($0) ? $0 : nil }
        return root.appending(path: provider ?? ProviderID.claude.rawValue, directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory)
    }

    /// Claude's `CLAUDE_CONFIG_DIR` (`<id>/config`). Meaningful for Claude accounts only: a Codex account never has a
    /// `config/` (its `CODEX_HOME` is `credentialDirectory`).
    func configDirectory(_ id: AccountID) -> URL {
        credentialDirectory(id).appending(path: "config", directoryHint: .isDirectory)
    }

    /// Idempotent. Codex: see `ensureCodexDirectory`; another provider: only creates `config/`. Claude: seeds `.claude.json` from the shared one without `oauthAccount` (so the account signs in on its own),
    /// links every other entry of the shared directory except the login files, and removes stale links to those.
    @discardableResult
    func ensureConfigDir(_ id: AccountID) throws -> URL {
        guard PercolatorPaths.isSafeFileName(id), !removing.contains(id), accounts.contains(where: { $0.id == id }) else {
            throw ProtocolError(code: .accountUnavailable, message: "No account \(id).")
        }
        let fm = FileManager.default
        let provider = accounts.first(where: { $0.id == id })?.provider
        if provider == ProviderID.codex.rawValue { return try ensureCodexDirectory(id) }
        let config = configDirectory(id)
        try fm.createDirectory(at: config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard provider == ProviderID.claude.rawValue else { return config }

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

    /// Entries of `~/.codex` a Codex account shares by symlink; never `auth.json`, sessions or history.
    static let codexShared = ["config.toml", "rules", "skills"]

    /// `CODEX_HOME` is the credential directory itself. Creates it (0700), links the shared entries that exist, drops
    /// links that dangle or point elsewhere (and any `auth.json` link), never replaces a real file. Idempotent.
    private func ensureCodexDirectory(_ id: AccountID) throws -> URL {
        let fm = FileManager.default
        let directory = credentialDirectory(id)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let auth = directory.appending(path: "auth.json")
        if (try? fm.destinationOfSymbolicLink(atPath: auth.path)) != nil { try fm.removeItem(at: auth) }
        for name in Self.codexShared {
            let link = directory.appending(path: name)
            let target = sharedCodexDirectory.appending(path: name)
            let targetExists = Self.exists(target)
            if let destination = try? fm.destinationOfSymbolicLink(atPath: link.path) {
                if targetExists, destination == target.path { continue }
                try fm.removeItem(at: link)
            } else if Self.exists(link) {
                continue
            }
            if targetExists { try fm.createSymbolicLink(at: link, withDestinationURL: target) }
        }
        return directory
    }

    // MARK: Private

    /// A provider names a directory in the accounts root: a safe file name that can't collide with `accounts.json` (or a
    /// temp file of its atomic write) and isn't hidden.
    static func isUsableProvider(_ name: String) -> Bool {
        PercolatorPaths.isSafeFileName(name) && !name.hasPrefix(".") && !name.hasPrefix("accounts.json")
    }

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
            version: Self.schemaVersion, accounts: accounts, retiredIDs: retiredIDs.sorted(), defaultAccountID: defaultAccountID,
            defaultAccountIDs: defaultAccountIDs.isEmpty ? nil : defaultAccountIDs
        ))
        try data.write(to: file, options: .atomic)
    }
}
