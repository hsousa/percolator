import Foundation

/// `host.usedRepositories`: the repositories on the host with conversations in an agent's own store (Claude Code, Codex)
/// that aren't projects yet. Reads only. Added in 280 (#1728).
public struct HostUsedRepositoriesParams: Codable, Hashable, Sendable {
    /// Also look into folders macOS guards, which may prompt on the host's screen: only once the person asked for it.
    public var includesGuarded: Bool

    public init(includesGuarded: Bool = false) { self.includesGuarded = includesGuarded }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        includesGuarded = try container.decodeIfPresent(Bool.self, forKey: .includesGuarded) ?? false
    }
}

/// `host.usedRepositories`' answer: paths, counts and dates, never anything said in a conversation. Added in 280 (#1728).
public struct HostUsedRepositories: Codable, Hashable, Sendable {
    /// The host's home, to shorten paths with.
    public var home: String
    /// The one used last first.
    public var repositories: [UsedRepository]
    /// Some conversations ran in folders macOS guards, which weren't looked into: asked again with `includesGuarded`.
    public var unchecked: Bool

    public init(home: String, repositories: [UsedRepository] = [], unchecked: Bool = false) {
        self.home = home
        self.repositories = repositories
        self.unchecked = unchecked
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        home = try container.decode(String.self, forKey: .home)
        repositories = container.decodeLossyList(UsedRepository.self, forKey: .repositories) ?? []
        unchecked = (try? container.decodeIfPresent(Bool.self, forKey: .unchecked)) ?? false
    }
}

/// A repository used with at least one agent. Added in 280 (#1728).
public struct UsedRepository: Codable, Hashable, Sendable {
    /// One provider's conversations in the repository, its worktrees included.
    public struct Use: Codable, Hashable, Sendable {
        public var provider: ProviderID
        public var conversations: Int
        public var lastUsed: Date

        public init(provider: ProviderID, conversations: Int, lastUsed: Date) {
            self.provider = provider
            self.conversations = conversations
            self.lastUsed = lastUsed
        }
    }

    /// The main checkout's root, symlinks resolved.
    public var path: String
    /// Each provider once, the one used last first.
    public var uses: [Use]
    /// What to warn about before it becomes a project (#544).
    public var risk: FolderRisk?

    public init(path: String, uses: [Use], risk: FolderRisk? = nil) {
        self.path = path
        self.uses = uses
        self.risk = risk
    }

    public var name: String { path == "/" ? "/" : (path as NSString).lastPathComponent }
    public var conversations: Int { uses.reduce(0) { $0 + $1.conversations } }
    public var lastUsed: Date { uses.map(\.lastUsed).max() ?? .distantPast }
}
