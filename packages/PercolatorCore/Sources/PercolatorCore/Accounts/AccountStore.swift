import Foundation
import OSLog
import PercolatorProtocol
internal import PercolatorStore

/// The registry of extra accounts, any provider's (daemon database), and their per-account directories:
/// `<provider>/<id>` holds the login (credential directory); for Claude, `claude/<id>/config` is a `CLAUDE_CONFIG_DIR`
/// that links only `claudeShared` from the person's own `~/.claude` (ADR 0054). Account ids are one namespace across providers.
/// A provider's default account is the person's own login (`~/.claude`) and is never stored here.
actor AccountStore {
    /// Its executor (#761): account create, rename, remove and default changes write the registry and lay out account directories synchronously, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.accounts"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Never linked into an account's directory: they hold the login and its refresh lock. A link by one of these names
    /// is removed wherever it points.
    static let neverShared = [".credentials.json", ".oauth_refresh.lock", "auth.json"]
    /// Entries of `~/.claude` a Claude account links (ADR 0054): config, instructions and extensions only. Transcripts,
    /// todos, history and every other entry stay private to the account.
    static let claudeShared = ["settings.json", "CLAUDE.md", "skills", "agents", "commands", "plugins", "hooks", "output-styles"]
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

    /// Idempotent; lays out the stored account's home (`ensureHome`) and answers its config directory (Codex: the
    /// home itself).
    @discardableResult
    func ensureConfigDir(_ id: AccountID) throws -> URL {
        guard PercolatorPaths.isSafeFileName(id), !removing.contains(id), let account = accounts.first(where: { $0.id == id }) else {
            throw ProtocolError(code: .accountUnavailable, message: "No account \(id).")
        }
        return try ensureHome(credentialDirectory(id), provider: account.provider)
    }

    /// `<root>/<provider>/default`: `provider`'s System account home (ADR 0054). `default` is reserved, so no stored
    /// account ever names it.
    func systemDirectory(_ provider: ProviderID) -> URL {
        root.appending(path: provider.rawValue, directoryHint: .isDirectory).appending(path: Account.defaultID, directoryHint: .isDirectory)
    }

    /// Every directory a provider keeps conversations under (#1728): each account's, System's, and with `includesPersons` the
    /// person's own `~/.claude` and `~/.codex`. Creates nothing; some may not exist.
    func conversationHomes(includesPersons: Bool) -> [ConversationHome] {
        let persons = [
            ConversationHome(provider: .claude, directory: sharedClaudeDirectory), ConversationHome(provider: .codex, directory: sharedCodexDirectory),
        ]
        func home(_ directory: URL, _ provider: ProviderID) -> ConversationHome {
            ConversationHome(provider: provider, directory: provider == .codex ? directory : directory.appending(path: "config", directoryHint: .isDirectory))
        }
        return (includesPersons ? persons : []) + [ProviderID.claude, .codex].map { home(systemDirectory($0), $0) }
            + accounts.map { home(credentialDirectory($0.id), ProviderID($0.provider)) }
    }

    /// Lays out `provider`'s System home like a stored account's and answers its config directory (Codex: the home,
    /// Claude: `config/`). `accountUnavailable` for a provider that can't name a directory or a home that can't be made
    /// (never the person's own home instead).
    @discardableResult
    func ensureSystemHome(_ provider: ProviderID) throws -> URL {
        guard Self.isUsableProvider(provider.rawValue) else {
            throw ProtocolError(code: .accountUnavailable, message: "No System account for \(provider.rawValue).")
        }
        do { return try ensureHome(systemDirectory(provider), provider: provider.rawValue) } catch {
            throw ProtocolError(
                code: .accountUnavailable,
                message: "The System \(provider.rawValue) directory can't be prepared: \(error.localizedDescription)"
            )
        }
    }

    /// Codex: `directory` is `CODEX_HOME` (0700) with the shared links. Claude: `config/` (0700) seeded with
    /// `.claude.json` from the shared one without `oauthAccount` (so the account signs in on its own) and the shared
    /// links. Another provider: only `config/`. Idempotent.
    private func ensureHome(_ directory: URL, provider: String) throws -> URL {
        let fm = FileManager.default
        if provider == ProviderID.codex.rawValue {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Self.syncSharedLinks(in: directory, from: sharedCodexDirectory, allowlist: Self.codexShared)
            return directory
        }
        let config = directory.appending(path: "config", directoryHint: .isDirectory)
        try fm.createDirectory(at: config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard provider == ProviderID.claude.rawValue else { return config }
        let seeded = config.appending(path: ".claude.json")
        if !Self.exists(seeded) {
            try seedClaudeJSON().write(to: seeded, options: .atomic)
        }
        try Self.syncSharedLinks(in: config, from: sharedClaudeDirectory, allowlist: Self.claudeShared)
        return config
    }

    /// Entries of `~/.codex` a Codex account links (ADR 0054); never `auth.json`, sessions, history or state.
    static let codexShared = ["config.toml", "rules", "skills", "AGENTS.md", "AGENTS.override.md", "prompts", "plugins"]

    /// Makes `directory`'s links into `shared` match `allowlist`: drops any `neverShared` link, any link into `shared`
    /// off the allowlist (older daemons linked more), and allowlisted links that dangle or point elsewhere; then links
    /// each allowlisted entry `shared` has. Never replaces or removes a real file or directory.
    private static func syncSharedLinks(in directory: URL, from shared: URL, allowlist: [String]) throws {
        let fm = FileManager.default
        let sharedPrefix = shared.standardizedFileURL.path + "/"
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] {
            let link = directory.appending(path: name)
            guard let destination = try? fm.destinationOfSymbolicLink(atPath: link.path) else { continue }
            let target = shared.appending(path: name)
            let keep: Bool
            if neverShared.contains(name) {
                keep = false
            } else if allowlist.contains(name) {
                keep = destination == target.path && exists(target)
            } else {
                keep = !URL(fileURLWithPath: destination).standardizedFileURL.path.hasPrefix(sharedPrefix)
            }
            if !keep { try fm.removeItem(at: link) }
        }
        for name in allowlist {
            let link = directory.appending(path: name)
            let target = shared.appending(path: name)
            guard exists(target), !exists(link) else { continue }
            try fm.createSymbolicLink(at: link, withDestinationURL: target)
        }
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
