import Foundation
import PercolatorClient
import PercolatorProtocol

/// The palette's "This Session" section: the window's own session's actions as first-class rows (what a Sessions row
/// offers in its ⌘K list, minus Open), so ⌘K inside a session finds Archive, New Terminal and the rest by typing. Shown
/// in the empty state too; never a Recent pick (the actions don't change with use). Nothing without a live window session.
@MainActor public final class CurrentSessionPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "this-session", title: paletteText("This Session"), order: 5)

    public let id = "this-session"
    public let sections = [CurrentSessionPalettePlugin.section]
    public let scopes = [PaletteScope(id: "this-session", title: paletteText("This Session"), sections: ["this-session"])]
    private let source: any PaletteSource
    private let actions: any PaletteActions

    public init(source: any PaletteSource, actions: any PaletteActions) {
        self.source = source
        self.actions = actions
    }

    public func items(in context: PaletteContext) -> [PaletteItem] {
        guard let id = context.session, let session = source.sessions(on: context.windowHost).first(where: { $0.id == id }),
              session.status != .archived
        else { return [] }
        let project = source.projects(on: context.windowHost).first { $0.id == session.projectID }
        return SessionsPalettePlugin.sessionActions(for: session, project: project, host: context.windowHost, actions: actions).map { action in
            PaletteItem(
                id: "this-session:\(action.id)", title: action.title, symbol: action.symbol, section: Self.section.id,
                keywords: ["session", session.name], host: context.windowHost, actions: [action])
        }
    }

    public func emptyStateItems(in context: PaletteContext) -> [PaletteItem] { items(in: context) }
    public func recentItems(in context: PaletteContext) -> [PaletteItem] { [] }
}
