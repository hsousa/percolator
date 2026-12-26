import Foundation
import PercolatorProtocol

/// What a browser tab or a link offers for an issue (#1617, ADR 0066): a session on it, or the one it already has. Pure.
public enum WorkItemOffer: Hashable, Sendable {
    case start(WorkItem)
    case show(WorkItem, SessionID)

    /// `session` = the one whose tab shows the issue; nil when that session is itself about it. Archived sessions don't
    /// count; several matches give the most recently active.
    public init?(_ item: WorkItem?, in session: Session?, among sessions: some Sequence<Session>) {
        guard let item, session?.workItem?.isSameItem(as: item) != true else { return nil }
        let match = sessions
            .filter { $0.status != .archived && $0.workItem?.isSameItem(as: item) == true }
            .max { ($0.lastActivityAt, $1.id.description) < ($1.lastActivityAt, $0.id.description) }
        self = match.map { .show(item, $0.id) } ?? .start(item)
    }

    public var item: WorkItem {
        switch self {
        case .start(let item), .show(let item, _): item
        }
    }

    /// The toolbar button's accessibility label (it shows only `symbol`).
    public var title: String {
        switch self {
        case .start: String(localized: "Start Session")
        case .show: String(localized: "Show Session")
        }
    }

    /// A menu row's or command's title, which names the issue where the button beside its page needn't.
    public var menuTitle: String {
        switch self {
        case .start(let item): String(localized: "Start Session on \(item.reference)…")
        case .show(let item, _): String(localized: "Show Session on \(item.reference)")
        }
    }

    public var symbol: String {
        switch self {
        case .start: "plus.bubble"
        case .show: "arrow.right.circle"
        }
    }
}

/// Which project a session on an issue starts in (#1617): only projects of the tab's own host, so nothing on host A
/// lands on host B.
public enum WorkItemProject: Equatable, Sendable {
    case project(ProjectID)
    /// No match or several: the person picks from these.
    case choose([Project])

    public static func resolve(_ item: WorkItem, tabProject: ProjectID?, projects: [Project]) -> WorkItemProject {
        let own = projects.first { $0.id == tabProject }
        guard let repository = item.repository else { return own.map { .project($0.id) } ?? .choose(projects) }
        guard let host = URL(string: item.url)?.host(), let key = RemoteKey(host: host, path: repository) else { return .choose(projects) }
        let matches = ProjectResolver.matches(key, in: projects)
        if let own, matches.contains(where: { $0.id == own.id }) { return .project(own.id) }
        switch matches.count {
        case 0: return .choose(projects)
        case 1: return .project(matches[0].id)
        default: return .choose(matches)
        }
    }
}

/// Insert Reference (#1617): what goes in a session's message field, unsent.
public enum WorkItemReference {
    public static func text(for item: WorkItem) -> String { "\(item.repository ?? "")\(item.reference) \(item.url)" }

    public static func menuTitle(for item: WorkItem) -> String { String(localized: "Insert Reference to \(item.reference)") }

    /// `draft` with the reference after what it holds.
    public static func appended(_ item: WorkItem, to draft: String) -> String {
        let separator = draft.last.map { $0.isWhitespace } ?? true ? "" : " "
        return "\(draft)\(separator)\(text(for: item)) "
    }
}

/// `sessions.issuePrompt` as the clients read and write it (#1617).
public struct IssuePromptSetting: Equatable, Sendable {
    public static var title: String { String(localized: "Issue prompt") }
    public static var detail: String {
        String(localized: """
        What New Session starts with when you open it from an issue. {n}, {ref}, {repo}, {title} and {url} are filled in from the \
        issue. Empty uses the default.
        """)
    }

    /// What applies; nil: the host doesn't know the setting (an older daemon, not loaded yet), so its row is hidden.
    public let template: String?
    let settings: ProjectSettings?

    public init(host: HostSettings?) {
        settings = nil
        template = host?.issuePrompt
    }

    public init(project: Project?) {
        settings = project?.settings
        template = project?.settings?[.issuePrompt].effective?.stringValue
    }

    /// What New Session in `project` is filled from: the project's, else its host's (a folder has no setting of its own),
    /// else the built-in.
    public static func template(project: Project?, host: HostSettings?) -> String {
        IssuePromptSetting(project: project).template ?? IssuePromptSetting(host: host).template ?? IssuePrompt.defaultTemplate
    }

    /// A project field's edit (User scope): a blank text goes back to what the project inherits; nil when nothing changes.
    public func write(_ text: String) -> SettingWrite? {
        guard IssuePrompt.template(text) != nil || text.utf8.count > IssuePrompt.maxTemplateBytes else {
            return settings?[.issuePrompt].user == nil ? nil : SettingWrite(key: .issuePrompt, user: .remove)
        }
        return SettingWrite.edit(.string(text), key: .issuePrompt, in: settings)
    }

    /// A host field's edit: blank or the built-in text removes the key.
    public static func hostValue(_ text: String) -> HostSettingValue {
        text == IssuePrompt.defaultTemplate || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .unset : .string(text)
    }
}
