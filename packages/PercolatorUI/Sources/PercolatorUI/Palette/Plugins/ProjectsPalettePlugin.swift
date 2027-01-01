import Foundation
import PercolatorClient
import PercolatorProtocol

/// The palette's Projects section (#865): each project on the hosts in scope. ↵ opens its home (a project without one:
/// New Session), with New Session, Project Settings (home only) and (This Mac) Reveal in Finder.
@MainActor public final class ProjectsPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "projects", title: paletteText("Projects"), order: 30)

    public let id = "projects"
    public let sections = [ProjectsPalettePlugin.section]
    public let scopes = [PaletteScope(id: "projects", title: paletteText("Projects"), sections: ["projects"])]
    private let source: any PaletteSource
    private let actions: any PaletteActions

    public init(source: any PaletteSource, actions: any PaletteActions) {
        self.source = source
        self.actions = actions
    }

    /// Host-qualified: a `HostID` isn't unique across Macs.
    public static func itemID(_ project: ProjectID, on host: HostRef) -> String { "project:\(host.rawValue):\(project)" }

    public func items(in context: PaletteContext) -> [PaletteItem] {
        (actions.capabilities.contains(.addProject) ? [addProjectItem(in: context)] : []) + context.targetHosts.flatMap { host in
            let spaces = source.spaces(on: host)
            return source.projects(on: host).map { item($0, space: spaces?.name(of: $0.id), host: host) }
        }
    }

    /// One row, never per project: the scoped host (the window's for All hosts) browses its folders (#916).
    private func addProjectItem(in context: PaletteContext) -> PaletteItem {
        let host: HostRef
        if case .host(let ref) = context.hostScope { host = ref } else { host = context.windowHost }
        let actions = actions
        return PaletteItem(
            id: "projects:add", title: paletteText("Add Project…"), symbol: "folder.badge.plus", section: Self.section.id,
            keywords: ["new", "folder", "repository", "open"],
            actions: [PaletteAction(id: "add-project", title: paletteText("Add Project…"), symbol: "folder.badge.plus", effect: .pushPage {
                actions.addProject(on: host)
            })])
    }

    /// `space`: the name of its space, on a host with several (#1581).
    private func item(_ project: Project, space: String?, host: HostRef) -> PaletteItem {
        PaletteItem(
            id: Self.itemID(project.id, on: host), title: project.name,
            subtitle: [space, Self.shortPath(project.path)].compactMap(\.self).joined(separator: " · "), symbol: "folder",
            section: Self.section.id, keywords: ["project"] + [space].compactMap(\.self), host: host,
            actions: actions(for: project, movesToSpace: space != nil, host: host),
            projectMark: PaletteProjectMark(project, host: host))
    }

    private func actions(for project: Project, movesToSpace: Bool, host: HostRef) -> [PaletteAction] {
        let actions = actions, id = project.id, path = project.path
        let newSession = PaletteAction(id: "new-session", title: paletteText("New Session…"), symbol: "plus.bubble", effect: .pushPage {
            actions.newSession(in: id, on: host)
        })
        // Project settings are on the project page (#892).
        let settings = PaletteAction(id: "settings", title: paletteText("Project Settings"), symbol: "gearshape") {
            actions.openProjectSettings(of: id, on: host)
        }
        var list = actions.capabilities.contains(.newSession) ? [newSession, settings] : [settings]
        if actions.canSetUp(project, on: host) { list.append(Self.setUpAction(of: id, on: host, actions: actions)) }
        if movesToSpace { list.append(SpacesPalettePlugin.moveAction(of: id, on: host, source: source, actions: actions)) }
        if host == .local, actions.capabilities.contains(.revealInFinder) {
            list.append(PaletteAction(id: "reveal", title: paletteText("Reveal in Finder"), symbol: "folder") { actions.revealInFinder(path) })
        }
        // The app's confirmation asks (#439): no palette step.
        list.append(PaletteAction(id: "remove-project", title: paletteText("Remove Project…"), symbol: "trash") {
            actions.removeProject(id, on: host)
        })
        return list
    }

    /// Set Up Project… (#1383), here and in Open….
    static func setUpAction(of project: ProjectID, on host: HostRef, actions: any PaletteActions) -> PaletteAction {
        PaletteAction(id: "set-up-project", title: paletteText("Set Up Project…"), symbol: "wand.and.stars") { actions.setUp(project, on: host) }
    }

    /// The path with the home folder as `~` (This Mac's convention; a remote's home differs, so only `/Users/<name>`).
    static func shortPath(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0].isEmpty, parts[1] == "Users", !parts[2].isEmpty else { return path }
        return (["~"] + parts.dropFirst(3)).joined(separator: "/")
    }
}
