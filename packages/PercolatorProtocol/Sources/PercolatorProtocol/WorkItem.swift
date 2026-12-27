import Foundation

/// Who tracks a work item. An open string (ADR 0066): one this build doesn't know still names and compares items.
public struct WorkItemTracker: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let github = WorkItemTracker(rawValue: "github")
    public static let linear = WorkItemTracker(rawValue: "linear")
    public static let jira = WorkItemTracker(rawValue: "jira")
    public static let gitlab = WorkItemTracker(rawValue: "gitlab")
    /// Gitea too: its addresses are the same.
    public static let forejo = WorkItemTracker(rawValue: "forejo")
}

/// The issue a session was started on (ADR 0066): a label, never authority. Made only by `WorkItemRecognizer` and by
/// decoding, which refuses anything malformed; a known tracker's item is rebuilt from its own `url`, so its parts are
/// always ones the recogniser accepts. Added in 245 (#1616).
public struct WorkItem: Codable, Hashable, Sendable {
    public let tracker: WorkItemTracker
    /// Equal for every address of the same issue, within its tracker (`isSameItem`). Persisted: changing how a tracker
    /// makes it orphans the sessions stored under the old one.
    public let key: String
    /// What people call it: `#1616`, `ENG-12`.
    public let reference: String
    /// `owner/repo`, for a tracker that has repositories.
    public let repository: String?
    /// The canonical address.
    public let url: String

    static let maxFieldLength = 512
    static let maxURLLength = 2048

    init(tracker: WorkItemTracker, key: String, reference: String, repository: String?, url: String) {
        self.tracker = tracker
        self.key = key
        self.reference = reference
        self.repository = repository
        self.url = url
    }

    /// The number or key alone: `1616`, `ENG-12`.
    public var number: String { reference.hasPrefix("#") ? String(reference.dropFirst()) : reference }

    /// What two addresses of one issue share: letter case and which address named it never matter.
    public struct Identity: Hashable, Sendable {
        let tracker: WorkItemTracker
        let key: String
    }

    /// GitLab and Forejo are one here: a remote alone (`#12`) doesn't say which of them its host runs, and their keys
    /// name the host (#1619).
    public var identity: Identity { Identity(tracker: Self.forges.contains(tracker) ? .gitlab : tracker, key: key) }
    private static let forges: [WorkItemTracker] = [.gitlab, .forejo]

    /// THE match between two items.
    public func isSameItem(as other: WorkItem) -> Bool { identity == other.identity }

    /// This issue as `address` names it (its tracker can be the other forge); nil for any other page. Needs no projects: the
    /// item's own host is already accepted.
    public func shown(at address: String) -> WorkItem? {
        (Self.forges.contains(tracker) ? Self.forges : [tracker]).lazy.compactMap { WorkItemRecognizer.item(for: address, as: $0) }
            .first { $0.isSameItem(as: self) }
    }

    private enum CodingKeys: String, CodingKey { case tracker, key, reference, repository, url }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let item = WorkItem(
            tracker: try container.decode(WorkItemTracker.self, forKey: .tracker), key: try container.decode(String.self, forKey: .key),
            reference: try container.decode(String.self, forKey: .reference),
            repository: try container.decodeIfPresent(String.self, forKey: .repository), url: try container.decode(String.self, forKey: .url)
        )
        guard let checked = item.checked else {
            throw DecodingError.dataCorruptedError(forKey: .key, in: container, debugDescription: "malformed work item")
        }
        self = checked
    }

    /// Nil when malformed. A known tracker's `url` must be an issue with this very key.
    private var checked: WorkItem? {
        guard tracker.rawValue.wholeMatch(of: /[a-z0-9-]{1,32}/) != nil, [key, reference, repository ?? "-"].allSatisfy(Self.isPlain) else { return nil }
        if WorkItemRecognizer.knows(tracker) {
            guard let own = WorkItemRecognizer.item(for: url, as: tracker), own.isSameItem(as: self) else { return nil }
            return own
        }
        guard url.utf8.count <= Self.maxURLLength, let address = URL(string: url), ["http", "https"].contains(address.scheme?.lowercased()),
              address.host()?.isEmpty == false, address.user() == nil, address.password() == nil else { return nil }
        return self
    }

    /// Shown as is: short, not empty, no control, format or line-breaking characters.
    private static func isPlain(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= maxFieldLength && text.unicodeScalars.allSatisfy {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: false
            default: true
            }
        }
    }
}

extension Sequence where Element == Session {
    /// THE sessions an issue can be shown in (ADR 0066, #1649): on a work item and not archived, most recently active first
    /// (ties by id). The first one on an issue is the one shown for it.
    public var onWorkItems: [Session] {
        filter { $0.status != .archived && $0.workItem != nil }.sorted {
            $0.lastActivityAt == $1.lastActivityAt ? $0.id.description < $1.id.description : $0.lastActivityAt > $1.lastActivityAt
        }
    }
}

/// THE recogniser of issue addresses (ADR 0066), for the daemon and both apps: reads only the address, never the page,
/// an account or the network. A new tracker is an entry in `trackers` with its tests.
public enum WorkItemRecognizer {
    private struct Entry: Sendable {
        let tracker: WorkItemTracker
        let item: @Sendable (URL) -> WorkItem?
        /// The address alone doesn't tell the tracker: its host must be one a project's remote uses.
        var needsRemote: @Sendable (WorkItem) -> Bool = { _ in false }
    }

    private static let trackers = [
        Entry(tracker: .github, item: github(for:)), Entry(tracker: .linear, item: KeyedIssueAddress.linear(for:)),
        Entry(tracker: .jira, item: KeyedIssueAddress.jira(for:)), Entry(tracker: .gitlab, item: ForgeIssueAddress.gitlab(for:)),
        Entry(tracker: .forejo, item: ForgeIssueAddress.forejo(for:), needsRemote: { !ForgeIssueAddress.isKnownForejo($0) }),
    ]

    static func knows(_ tracker: WorkItemTracker) -> Bool { trackers.contains { $0.tracker == tracker } }

    /// The issue `url` shows; nil for any other page (a pull request is not a work item). `projects` = the host's whose
    /// tab, link or prompt this is: a self-hosted Forejo is known only by their remotes. Read only for such an address.
    public static func item(for url: URL, projects: @autoclosure () -> [Project] = []) -> WorkItem? {
        guard url.absoluteString.utf8.count <= WorkItem.maxURLLength else { return nil }
        for entry in trackers {
            guard let item = entry.item(url) else { continue }
            return !entry.needsRemote(item) || ForgeIssueAddress.isHostOfARemote(item, in: projects()) ? item : nil
        }
        return nil
    }

    /// The issue the address `text` shows.
    public static func item(for text: String, projects: @autoclosure () -> [Project] = []) -> WorkItem? {
        guard text.utf8.count <= WorkItem.maxURLLength else { return nil }
        return URL(string: text).flatMap { item(for: $0, projects: projects()) }
    }

    /// `text` read as an address of `tracker`, on any host it could have.
    static func item(for text: String, as tracker: WorkItemTracker) -> WorkItem? {
        guard text.utf8.count <= WorkItem.maxURLLength, let url = URL(string: text) else { return nil }
        return trackers.first { $0.tracker == tracker }?.item(url)
    }

    /// Issue `number` of the GitLab or Forejo repository `remote` names; nil for GitHub's and other known hosts' remotes.
    public static func forgeItem(remote: GitRemote, number: String) -> WorkItem? { ForgeIssueAddress.item(remote: remote, number: number) }

    /// Issue `number` of the GitHub repository `owner/name`; nil unless the parts are ones GitHub allows.
    public static func github(owner: String, repository name: String, number: String) -> WorkItem? {
        guard let repository = GitHubAddress.Repository(owner: owner, name: name), let number = GitHubAddress.number(number) else { return nil }
        return github(repository, number)
    }

    private static func github(for url: URL) -> WorkItem? {
        if let panel = GitHubAddress.projectPanelIssue(of: url) { return github(panel.repository, panel.number) }
        guard let path = GitHubAddress.segments(of: url), path.count >= 4, path[2] == "issues" else { return nil }
        return github(owner: path[0], repository: path[1], number: path[3])
    }

    private static func github(_ repository: GitHubAddress.Repository, _ number: Int) -> WorkItem {
        let name = "\(repository.owner)/\(repository.name)"
        return WorkItem(
            tracker: .github, key: "\(name.lowercased())#\(number)", reference: "#\(number)", repository: name,
            url: "https://github.com/\(name)/issues/\(number)"
        )
    }
}
