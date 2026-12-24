import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a panel click does on the clicking device only (#1424): copy to its pasteboard, show a session in its window,
/// Add Project for a project pick that matched none (#1411's flow on the panel's host), and put text or a file into an
/// agent's composer draft (#1425). Set by the app on the view hosting a panel tab (`\.panelHostActions`); without it copy,
/// show and insert are dropped and Add Project isn't offered.
public struct PanelHostActions: Sendable {
    public var pasteboard: MessagePasteboard
    public var show: @MainActor @Sendable (SessionID) -> Void
    public var addProject: (@MainActor @Sendable () -> Void)?
    /// `composer.insert`: the window puts it into the agent's draft (`AgentSurfaceState.insert(_:)`) and shows the agent.
    public var insert: (@MainActor @Sendable (PanelComposerInsert, SessionID) -> Void)?
    /// Shows the tab's `PanelSettingsSheet` (#1568): `settings.open`, and iOS's ⋯ > Settings. Nil from a daemon too old for it.
    public var configure: (@MainActor @Sendable (PanelTabKey) -> Void)?

    public init(
        pasteboard: MessagePasteboard = .system, show: @escaping @MainActor @Sendable (SessionID) -> Void,
        addProject: (@MainActor @Sendable () -> Void)? = nil,
        insert: (@MainActor @Sendable (PanelComposerInsert, SessionID) -> Void)? = nil,
        configure: (@MainActor @Sendable (PanelTabKey) -> Void)? = nil
    ) {
        self.configure = configure
        self.pasteboard = pasteboard
        self.show = show
        self.addProject = addProject
        self.insert = insert
    }
}

extension EnvironmentValues {
    @Entry public var panelHostActions: PanelHostActions?
}

/// `PanelEffects` over a window's `PanelHostActions`.
@MainActor
final class PanelHostEffects: PanelEffects {
    let actions: PanelHostActions

    init(_ actions: PanelHostActions) { self.actions = actions }

    func copy(_ text: String) { actions.pasteboard.setString(text) }
    func show(session: SessionID) { actions.show(session) }
    func insert(_ insert: PanelComposerInsert, in session: SessionID) { actions.insert?(insert, session) }
    func showSettings(of tab: PanelTabKey) { actions.configure?(tab) }
}

/// The project pick's words (#1424): which remote, and what to do when none of the host's projects holds it.
enum PanelPickText {
    static func title(_ pick: PanelProjectPick) -> String {
        let name = RemoteKey(parsing: pick.remote)?.path ?? pick.remote
        return pick.projects.isEmpty
            ? String(localized: "No project holds \(name)", bundle: #bundle)
            : String(localized: "Open \(name) in…", bundle: #bundle)
    }

    static func message(_ pick: PanelProjectPick, canAdd: Bool) -> String? {
        guard pick.projects.isEmpty else { return nil }
        return canAdd
            ? String(localized: "Add it as a project, then click again, or pick a project to use.", bundle: #bundle)
            : String(localized: "Pick a project to use.", bundle: #bundle)
    }
}
