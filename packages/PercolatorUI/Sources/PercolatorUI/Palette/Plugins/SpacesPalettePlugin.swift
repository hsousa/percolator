import Foundation
import PercolatorClient
import PercolatorProtocol

/// A host's spaces as the palette reads them (#1581).
public struct PaletteSpaces: Sendable {
    public let layout: SidebarLayout
    /// The one the window shows; nil on a host it doesn't show.
    public let shown: SpaceID?

    /// Nil with fewer than two spaces: nothing to switch, move or name.
    public init?(layout: SidebarLayout, shown: SpaceID?) {
        guard layout.spaces.count > 1 else { return nil }
        self.layout = layout
        self.shown = shown
    }

    /// The name of the space `project` is in.
    public func name(of project: ProjectID) -> String? {
        let id = layout.space(containing: project)
        return layout.spaces.first { $0.id == id }?.name
    }
}

/// The palette's Spaces section (#1581): each space of the hosts in scope, ↵ shows it; and Move Project to Space… for the
/// window's project.
@MainActor public final class SpacesPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "spaces", title: paletteText("Spaces"), order: 28)

    public let id = "spaces"
    public let sections = [SpacesPalettePlugin.section]
    private let source: any PaletteSource
    private let actions: any PaletteActions

    public init(source: any PaletteSource, actions: any PaletteActions) {
        self.source = source
        self.actions = actions
    }

    /// Host-qualified: a `HostID` isn't unique across Macs.
    public static func itemID(_ space: SpaceID, on host: HostRef) -> String { "space:\(host.rawValue):\(space)" }

    public func items(in context: PaletteContext) -> [PaletteItem] {
        context.targetHosts.flatMap { host in
            source.spaces(on: host).map { spaces in
                spaces.layout.spaces.enumerated().map { index, space in item(space, at: index, in: spaces, host: host, context: context) }
            } ?? []
        } + moveItem(in: context)
    }

    private func item(_ space: SidebarSpace, at index: Int, in spaces: PaletteSpaces, host: HostRef, context: PaletteContext) -> PaletteItem {
        let actions = actions, id = space.id
        let command = host == context.windowHost ? AppCommandRegistry.builtIn.command(AppCommandRegistry.spaceCommandID(index + 1)) : nil
        return PaletteItem(
            id: Self.itemID(id, on: host), title: space.name, subtitle: paletteText("Switch to Space"), symbol: "square.stack",
            section: Self.section.id, keywords: [paletteText("Switch to Space"), paletteText("Switch to \(space.name)")], host: host,
            shortcut: command?.shortcut?.displayText,
            actions: [PaletteAction(id: "show", title: paletteText("Switch to Space"), symbol: "arrow.right.circle") {
                actions.showSpace(id, on: host)
            }],
            isChecked: spaces.shown == id)
    }

    /// The window's project only: another one moves from its own row (`ProjectsPalettePlugin`).
    private func moveItem(in context: PaletteContext) -> [PaletteItem] {
        let host = context.windowHost
        guard let id = context.project, context.targetHosts.contains(host), source.spaces(on: host)?.name(of: id) != nil,
              let project = source.projects(on: host).first(where: { $0.id == id }) else { return [] }
        return [PaletteItem(
            id: "spaces:move-project", title: paletteText("Move Project to Space…"), subtitle: project.name, symbol: "arrow.right.square",
            section: Self.section.id, keywords: ["group", project.name], host: host,
            actions: [Self.moveAction(of: id, on: host, source: source, actions: actions)])]
    }

    /// Move to Space…: pushes the host's spaces as they are then, the project's own checked.
    static func moveAction(of project: ProjectID, on host: HostRef, source: any PaletteSource, actions: any PaletteActions) -> PaletteAction {
        PaletteAction(id: "move-to-space", title: paletteText("Move to Space…"), symbol: "arrow.right.square", effect: .pushPage {
            guard let layout = source.spaces(on: host)?.layout else { return nil }
            let items = MoveToSpaceMenu(moving: .project(project), in: layout).items.map { space in
                PaletteItem(
                    id: "move-to-space:\(space.id)", title: space.name, symbol: "square.stack", section: "move-to-space",
                    actions: [PaletteAction(id: "move", title: paletteText("Move Here")) { actions.moveProject(project, to: space.id, on: host) }],
                    recordsUse: false, isChecked: space.isCurrent)
            }
            return items.isEmpty ? nil : PalettePage(id: "move-to-space", title: paletteText("Move to Space"), content: .list(items))
        })
    }
}
