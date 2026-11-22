import Foundation
import PercolatorClient
import PercolatorProtocol

/// New Session's rules (#866, prompt first #209): the workspace choices and the request they send, the branch lists, the
/// built-ins refused as a first prompt, and where each setting shown comes from. Pure, so the palette page only draws.
public enum NewSessionRules {
    /// The header's workspace ▾ choice.
    public enum Workspace: Hashable, Sendable {
        /// The project's `sessions.defaultWorkspace` (the daemon decides).
        case projectDefault
        case root
        /// A new worktree from `base` (nil: the daemon's configured base); its branch is named from the prompt.
        case newWorktree(base: String?)
        case existingBranch(String)

        /// What `session.create` gets.
        public var request: WorkspaceRequest? {
            switch self {
            case .projectDefault: nil
            case .root: .root
            case .newWorktree(let base): .newWorktree(branch: nil, baseRef: base)
            case .existingBranch(let name): .existingBranch(name: name)
            }
        }
    }

    /// The project's branches for the workspace list, loaded per project.
    public enum BranchList: Equatable, Sendable {
        case loading
        case loaded(ProjectBranches)
        /// The list couldn't be read: only the branch rows are missing.
        case failed

        public struct Entry: Equatable, Identifiable, Sendable {
            public let name: String
            /// The worktree path holding it (the project folder included); nil when it is free.
            public let checkedOutIn: String?
            public var isSelectable: Bool { checkedOutIn == nil }
            public var id: String { name }
        }

        public var error: String? { self == .failed ? NewSessionRules.branchesError : nil }

        /// The configured base; nil until loaded, so the daemon's own default applies.
        public var defaultBase: String? {
            guard case .loaded(let list) = self else { return nil }
            return list.defaultBase
        }

        /// Bases for a new worktree: the configured base first, then the local branches.
        public var baseChoices: [String] {
            guard case .loaded(let list) = self else { return [] }
            return [list.defaultBase] + list.branches.map(\.name).filter { $0 != list.defaultBase }
        }

        /// Every local branch; one checked out somewhere is listed but not selectable.
        public var existingChoices: [Entry] {
            guard case .loaded(let list) = self else { return [] }
            return list.branches.map { Entry(name: $0.name, checkedOutIn: $0.checkedOutIn) }
        }

        public func isSelectable(_ name: String) -> Bool { existingChoices.contains { $0.name == name && $0.isSelectable } }
    }

    static let branchesError = String(localized: "Couldn't list branches", bundle: #bundle)

    /// The composer's own commands: they act on a running session, so they can't be a first prompt.
    static let builtInCommands = ComposerCommands.builtIn

    /// Why the prompt can't start a session: one of the composer's built-ins (matched as the composer does: the text
    /// starts with `/`, the first word is the name, ignoring case). Any other `/command`, a path such as `/usr/bin`, or
    /// text with a leading space is sent as typed.
    public static func promptProblem(_ prompt: String) -> String? {
        guard prompt.hasPrefix("/") else { return nil }
        let word = prompt.dropFirst().prefix { !$0.isWhitespace }.lowercased()
        guard builtInCommands.contains(word) else { return nil }
        return String(localized: "/\(word) only works in a running session.", bundle: #bundle)
    }

    /// The prompt as typed (the daemon sends it unchanged), or nil when there is no text.
    public static func promptToSend(_ prompt: String) -> String? {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : prompt
    }

    /// The provider to send: explicit when the host offers a choice or it isn't Claude, else nil (a single-provider host's
    /// wire is unchanged).
    public static func providerToSend(_ provider: ProviderID, choiceOffered: Bool) -> ProviderID? {
        choiceOffered || provider != .claude ? provider : nil
    }

    /// The settings to send: only the fields picked here (nil fields resolve on the daemon); nothing picked is nil.
    public static func settingsToSend(_ picks: AgentSettings) -> AgentSettings? { picks.isEmpty ? nil : picks }

    // MARK: Labels

    /// The header's workspace ▾ title.
    public static func title(_ workspace: Workspace, defaultWorkspace: DefaultWorkspace?, isGitRepository: Bool) -> String {
        switch workspace {
        case .projectDefault:
            guard isGitRepository else { return String(localized: "Project folder", bundle: #bundle) }
            return switch defaultWorkspace {
            case .worktree?: String(localized: "New worktree (default)", bundle: #bundle)
            case .root?: String(localized: "Project folder (default)", bundle: #bundle)
            case nil: String(localized: "Project default", bundle: #bundle)
            }
        case .root: return String(localized: "Project folder", bundle: #bundle)
        case .newWorktree(let base): return base.map { String(localized: "New worktree from \($0)", bundle: #bundle) }
            ?? String(localized: "New worktree", bundle: #bundle)
        case .existingBranch(let name): return String(localized: "Branch \(name)", bundle: #bundle)
        }
    }

    /// An existing branch row's subtitle: where a branch in use is checked out.
    public static func checkedOutText(_ entry: BranchList.Entry, projectPath: String) -> String? {
        guard let path = entry.checkedOutIn else { return nil }
        let held = URL(fileURLWithPath: path).standardizedFileURL.path
        let project = URL(fileURLWithPath: projectPath).standardizedFileURL.path
        let place = held == project ? String(localized: "the project folder", bundle: #bundle) : URL(fileURLWithPath: path).lastPathComponent
        return String(localized: "Checked out in \(place)", bundle: #bundle)
    }

    // MARK: Sources (#668)

    /// Where a shown setting comes from.
    public enum Source: Equatable, Sendable {
        /// Picked here (status bar menu or `/model`, `/effort`, `/mode`).
        case picked
        /// The project's layered default.
        case project
        case inherited(AgentDefaultsPresentation.Source)
    }

    /// The hover text of a status bar item: "Model from the project default".
    public static func sourceText(_ field: AgentDefaultsPresentation.Field, _ source: Source?) -> String? {
        guard let source else { return nil }
        let name = switch field {
        case .model: String(localized: "Model", bundle: #bundle)
        case .effort: String(localized: "Effort", bundle: #bundle)
        case .permissionMode: String(localized: "Mode", bundle: #bundle)
        }
        return switch source {
        case .picked: String(localized: "\(name) picked here", bundle: #bundle)
        case .project: String(localized: "\(name) from the project's settings", bundle: #bundle)
        case .inherited(.globalConfig): String(localized: "\(name) from the global config", bundle: #bundle)
        case .inherited(.host): String(localized: "\(name) from this host's default", bundle: #bundle)
        case .inherited(.cli): String(localized: "\(name) the CLI starts with", bundle: #bundle)
        }
    }
}
