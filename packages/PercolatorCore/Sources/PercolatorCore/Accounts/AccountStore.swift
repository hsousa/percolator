import Foundation
import OSLog
import PercolatorProtocol
internal import PercolatorStore

/// The registry of extra accounts, any provider's (daemon database), and their per-account directories:
/// `<provider>/<id>` holds the login (credential directory); for Claude, `claude/<id>/config` is a `CLAUDE_CONFIG_DIR`
/// that shares everything but the login with the person's own `~/.claude`. Account ids are one namespace across providers.
/// A provider's default account is the person's own login (`~/.claude`) and is never stored here.
actor AccountStore {
    /// Its executor (#761): account create, rename, remove and default changes write the registry and lay out account directories synchronously, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.accounts"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Never linked into an account's config directory: they hold the login and its refresh lock.
    static let neverShared = [".credentials.json", ".oauth_refresh.lock"]
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "accounts")

    private let root: URL
    /// nil without a database, or after a failed `load` (writing then would replace rows never read).
    private var database: DaemonDatabase?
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
        root: URL, database: DaemonDatabase?, sharedClaudeDirectory: URL, sharedClaudeJSON: URL,
        sharedCodexDirectory: URL,
        now: @Sendable @escaping () -> Date = Date.init
    ) {
        self.root = root
        self.database = database
        self.sharedClaudeDirectory = sharedClaudeDirectory
        self.sharedClaudeJSON = sharedClaudeJSON
        self.sharedCodexDirectory = sharedCodexDirectory
        self.now = now
    }

    /// Claude's host-wide default (the only one before #221); nil is the Default account.
    var defaultAccountID: AccountID? { defaultAccountIDs[.claude] }

    func defaultAccountID(for provider: ProviderID) -> AccountID? { defaultAccountIDs[provider] }

    /// A row that doesn't decode as a usable account is dropped and its id retired. A registry that can't be read loads
    /// empty (logged) and the store stops writing.
    func load() {
        accounts = []
        retiredIDs = []
        defaultAccountIDs = [:]
        revision += 1
        guard let database else { return }
        do {
            let decoder = PercolatorJSON.decoder()
            var retired = Set(try database.entities(.retiredAccount).map(\.id))
            var loaded: [Account] = []
            for row in try database.entities(.account) {
                guard let account = try? decoder.decode(Account.self, from: row.json), account.id == row.id,
                      PercolatorPaths.isSafeFileName(account.id), !Account.isSystem(account.id),
                      Self.isUsableProvider(account.provider) else {
                    // A dropped account's id stays taken: the next save would otherwise erase it and a create could reuse it.
                    Self.logger.error("Dropping an unusable account row \(row.id, privacy: .public)")
                    retired.insert(row.id)
                    continue
                }
                loaded.append(account)
            }
            // Stored as is, even naming no loaded account.
            var defaults: [ProviderID: AccountID] = [:]
            for row in try database.entities(.accountDefault) {
                guard let id = try? decoder.decode(AccountID.self, from: row.json), id != Account.defaultID else { continue }
                defaults[ProviderID(row.id)] = id
            }
            accounts = loaded
            retiredIDs = retired
            defaultAccountIDs = defaults
        } catch {
            Self.logger.error("The accounts can't be read: \(String(describing: error), privacy: .public)")
            self.database = nil
        }
    }

    func list() -> [Account] { Self.listed(accounts) }

    /// Every listing's order: by label, ignoring case (`alpha` before `Zed`), ties by id. The registry keeps the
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

    /// The id is the label's slug, suffixed `-2`, `-3`… past any current or removed account's id and any account
    /// directory already there (a login lost with an old database is never taken over), whatever the provider.
    /// `invalidRequest` for a provider that isn't a safe directory name.
    func create(label: String, provider: ProviderID = .claude) throws -> Account {
        guard Self.isUsableProvider(provider.rawValue) else {
            throw ProtocolError(code: .invalidRequest, message: "Invalid provider \(provider).")
        }
        // Before any directory work: unread accounts may own the directory this id would name.
        guard database != nil else { throw ProtocolError.databaseUnavailable }
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        try checkLabel(label, excluding: nil)
        var base = String(Slug.make(label, fallback: "account").prefix(64))
        while base.hasSuffix("-") { base.removeLast() }
        if base.isEmpty { base = "account" }
        var id = base
        var suffix = 2
        while id == Account.defaultID || retiredIDs.contains(id) || accounts.contains(where: { $0.id == id })
            || hasDirectory(id) {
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

    /// Retires the id for good (sessions and projects may still pin it). The host-wide default goes back to Default if it was this account.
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

    /// A provider names a directory in the accounts root: a safe file name that isn't hidden, nor one the registry file
    /// older daemons kept there used.
    static func isUsableProvider(_ name: String) -> Bool {
        PercolatorPaths.isSafeFileName(name) && !name.hasPrefix(".") && !name.hasPrefix("accounts.json")
    }

    /// Whether any provider's folder holds `id`.
    private func hasDirectory(_ id: AccountID) -> Bool {
        let providers = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return providers.contains { Self.exists(root.appending(path: $0).appending(path: id)) }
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

    /// The whole registry in one transaction.
    private func save() throws {
        guard let database else { throw ProtocolError.databaseUnavailable }
        let encoder = PercolatorJSON.encoder()
        let accountRows = try accounts.map { EntityRow(id: $0.id, json: try encoder.encode($0)) }
        let retiredRows = retiredIDs.sorted().map { EntityRow(id: $0, json: Data("true".utf8)) }
        let defaultRows = try defaultAccountIDs.sorted { $0.key < $1.key }.map {
            EntityRow(id: $0.key.rawValue, json: try encoder.encode($0.value))
        }
        try database.writeEntities { writer in
            try writer.replace(.account, with: accountRows)
            try writer.replace(.retiredAccount, with: retiredRows)
            try writer.replace(.accountDefault, with: defaultRows)
        }
    }
}
