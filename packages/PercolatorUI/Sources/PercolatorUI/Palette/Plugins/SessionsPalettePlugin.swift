import Foundation
import PercolatorClient
import PercolatorProtocol

/// The palette's Sessions section (#865): every live session on the hosts in scope but project workspaces (the project's own item opens one), named with its project and branch, its agents' providers as keywords. ↵ shows it in this window, ⌘↵ in a new
/// one. Before anything is typed: the most recently active ones, the window's own left out.
@MainActor public final class SessionsPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "sessions", title: paletteText("Sessions"), order: 10)
    /// The empty state's most sessions.
    public static let emptyStateCount = 5

    public let id = "sessions"
    public let sections = [SessionsPalettePlugin.section]
    public let scopes = [PaletteScope(id: "sessions", title: paletteText("Sessions"), sections: ["sessions"])]
    private let source: any PaletteSource
    private let actions: any PaletteActions

    public init(source: any PaletteSource, actions: any PaletteActions) {
        self.source = source
        self.actions = actions
    }

    /// Host-qualified: a `HostID` isn't unique across Macs.
    public static func itemID(_ session: SessionID, on host: HostRef) -> String { "session:\(host.rawValue):\(session)" }

    public func items(in context: PaletteContext) -> [PaletteItem] {
        live(in: context).map { item($0) }
    }

    /// Recent picks never bring back the window's own session (it is shown already).
    public func recentItems(in context: PaletteContext) -> [PaletteItem] {
        live(in: context).filter { !Self.isWindowSession($0, in: context) }.map { item($0) }
    }

    public func emptyStateItems(in context: PaletteContext) -> [PaletteItem] {
        live(in: context).filter { !Self.isWindowSession($0, in: context) }
            .sorted { $0.session.lastActivityAt > $1.session.lastActivityAt }
            .prefix(Self.emptyStateCount)
            .map { item($0) }
    }

    private struct Entry {
        let session: Session
        let project: Project?
        /// The name of its project's space, on a host with several (#1581).
        let space: String?
        let host: HostRef
    }

    private static func isWindowSession(_ entry: Entry, in context: PaletteContext) -> Bool {
        entry.host == context.windowHost && entry.session.id == context.session
    }

    private func live(in context: PaletteContext) -> [Entry] {
        context.targetHosts.flatMap { host -> [Entry] in
            let projects = source.projects(on: host), spaces = source.spaces(on: host)
            let workspaces = Set(projects.compactMap(\.workspaceSessionID))
            return source.sessions(on: host)
                .filter { $0.status != .archived && !workspaces.contains($0.id) }
                .map { session in
                    Entry(
                        session: session, project: projects.first { $0.id == session.projectID }, space: spaces?.name(of: session.projectID), host: host)
                }
        }
    }

    private func item(_ entry: Entry) -> PaletteItem {
        let session = entry.session, project = entry.project, host = entry.host
        let branch = Self.branch(of: session)
        let subtitle = [entry.space, project?.name, branch].compactMap(\.self).joined(separator: " · ")
        let providers = session.agents.map(\.resolvedProvider.rawValue)
        return PaletteItem(
            id: Self.itemID(session.id, on: host), title: session.name, subtitle: subtitle.isEmpty ? nil : subtitle,
            symbol: "bubble.left.and.text.bubble.right", section: Self.section.id,
            keywords: [entry.space, project?.name, branch].compactMap(\.self) + providers, host: host,
            actions: actions(for: session, project: project, branch: branch, host: host))
    }

    private func actions(for session: Session, project: Project?, branch: String?, host: HostRef) -> [PaletteAction] {
        let actions = actions, id = session.id
        var open = [
            PaletteAction(id: "open", title: paletteText("Open"), symbol: "arrow.right.circle") {
                actions.open(session: id, on: host, newWindow: false)
            },
        ]
        if actions.capabilities.contains(.newWindow) {
            open.append(PaletteAction(id: "open-new-window", title: paletteText("Open in New Window"), symbol: "macwindow.badge.plus") {
                actions.open(session: id, on: host, newWindow: true)
            })
        }
        return open + Self.sessionActions(for: session, project: project, host: host, actions: actions)
    }

    /// What a session offers beyond showing it: the row's ⌘K list, and the "This Session" section's rows for the window's
    /// own (`CurrentSessionPalettePlugin`). Archive runs directly: the app's own dialogs ask when work runs or changes are
    /// left (`requestArchive`). A project's workspace (#1635) has no Archive, Rename or Fork.
    static func sessionActions(for session: Session, project: Project?, host: HostRef, actions: any PaletteActions) -> [PaletteAction] {
        let id = session.id, projectID = session.projectID
        let branch = branch(of: session), path = path(of: session, project: project)
        let capabilities = actions.capabilities
        var list = [
            PaletteAction(id: "new-terminal", title: paletteText("New Terminal"), symbol: "terminal") {
                actions.newTerminal(in: id, on: host)
            },
        ]
        if capabilities.contains(.newSession) {
            list.append(PaletteAction(id: "new-session", title: paletteText("New Session in Project…"), symbol: "plus.bubble", effect: .pushPage {
                actions.newSession(in: projectID, on: host)
            }))
        }
        if capabilities.contains(.renameSession), RenameSessionModel.canRename(session) {
            list.append(PaletteAction(id: "rename", title: paletteText("Rename Session…"), symbol: "pencil", effect: .pushPage {
                actions.renameSession(id, on: host)
            }))
        }
        if !session.isProjectWorkspace, actions.canFork(session, on: host) {
            list.append(PaletteAction(id: "fork", title: paletteText("Fork Session…"), symbol: "arrow.triangle.branch", effect: .pushPage {
                actions.forkSession(id, on: host)
            }))
        }
        if let branch {
            list.append(PaletteAction(id: "copy-branch", title: paletteText("Copy Branch Name"), symbol: "doc.on.doc") {
                actions.copy(branch)
            })
        }
        if let path {
            list.append(PaletteAction(id: "copy-path", title: paletteText("Copy Path"), symbol: "doc.on.doc") { actions.copy(path) })
            if host == .local, capabilities.contains(.revealInFinder) {
                list.append(PaletteAction(id: "reveal", title: paletteText("Reveal in Finder"), symbol: "folder") {
                    actions.revealInFinder(path)
                })
            }
        }
        if actions.canRunSetup(session, on: host) {
            list.append(PaletteAction(id: "run-setup", title: paletteText("Run Setup Again"), symbol: "wrench.and.screwdriver") {
                actions.runSetup(session: id, on: host)
            })
        }
        if session.plan != nil {
            list.append(PaletteAction(id: "revoke-spawn-plan", title: paletteText("End Session Plan"), symbol: "xmark.circle") {
                actions.revokeSpawnPlan(session: id, on: host)
            })
        }
        if SessionControls.canStop(session) {
            list.append(PaletteAction(id: "stop", title: paletteText("Stop Session"), symbol: "stop.circle") {
                actions.stopSession(id, on: host)
            })
        }
        if !session.isProjectWorkspace {
            list.append(PaletteAction(id: "archive", title: paletteText("Archive Session"), symbol: "archivebox") {
                actions.archive(session: id, on: host)
            })
        }
        return list
    }

    /// The checked-out branch: the worktree's, else what git last read.
    static func branch(of session: Session) -> String? {
        if case .worktree(_, let branch?, _, _) = session.workspace, !branch.isEmpty { return branch }
        guard let branch = session.git?.branch, !branch.isEmpty, session.git?.detached != true else { return nil }
        return branch
    }

    /// The session's folder on its host: the worktree, else the project root.
    static func path(of session: Session, project: Project?) -> String? {
        switch session.workspace {
        case .worktree(let path, _, _, _): path
        case .root: project?.path
        }
    }
}
