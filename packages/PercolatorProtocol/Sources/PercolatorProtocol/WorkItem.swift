import Foundation

/// Who tracks a work item. An open string (ADR 0066): one this build doesn't know still names and compares items.
public struct WorkItemTracker: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let github = WorkItemTracker(rawValue: "github")
    public static let linear = WorkItemTracker(rawValue: "linear")
    public static let jira = WorkItemTracker(rawValue: "jira")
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

    /// THE match between two items: letter case and which address named them never matter.
    public func isSameItem(as other: WorkItem) -> Bool { tracker == other.tracker && key == other.key }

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
            guard let own = WorkItemRecognizer.item(for: url), own.isSameItem(as: self) else { return nil }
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

/// THE recogniser of issue addresses (ADR 0066), for the daemon and both apps: reads only the address, never the page,
/// an account or the network. A new tracker is an entry in `trackers` with its tests.
public enum WorkItemRecognizer {
    private struct Entry: Sendable {
        let tracker: WorkItemTracker
        let item: @Sendable (URL) -> WorkItem?
    }

    private static let trackers = [
        Entry(tracker: .github, item: github(for:)), Entry(tracker: .linear, item: KeyedIssueAddress.linear(for:)),
        Entry(tracker: .jira, item: KeyedIssueAddress.jira(for:)),
    ]

    static func knows(_ tracker: WorkItemTracker) -> Bool { trackers.contains { $0.tracker == tracker } }

    /// The issue `url` shows; nil for any other page (a pull request is not a work item).
    public static func item(for url: URL) -> WorkItem? {
        guard url.absoluteString.utf8.count <= WorkItem.maxURLLength else { return nil }
        return trackers.lazy.compactMap { $0.item(url) }.first
    }

    /// The issue the address `text` shows.
    public static func item(for text: String) -> WorkItem? {
        guard text.utf8.count <= WorkItem.maxURLLength else { return nil }
        return URL(string: text).flatMap { item(for: $0) }
    }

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
