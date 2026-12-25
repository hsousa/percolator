import Foundation
import Observation
import PercolatorProtocol

/// The settings sheet of one panel tab (#1568): the panel as the tab's session has it (`panel.list`, so one that is only in a
/// worktree too), and the model that writes each level. The values are read from the store's mirror (`PanelSettingsValues`).
@MainActor @Observable
public final class PanelSettingsSheetModel: Identifiable {
    public enum Phase {
        case loading
        /// The panel, and the writes of its scope.
        case loaded(PanelInfo, PanelSettingsModel)
        /// Removed or renamed since the tab opened.
        case missing
        case failed(any Error)
    }

    public let key: PanelTabKey
    public let store: DaemonStore
    /// The panel's name.
    public let panel: String
    public private(set) var phase: Phase = .loading
    @ObservationIgnored private let project: ProjectID

    /// Nil when the tab or its session is gone.
    public init?(store: DaemonStore, key: PanelTabKey) {
        guard let session = store.session(key.session), let tab = session.panelTabs?.first(where: { $0.id == key.tab }) else { return nil }
        self.store = store
        self.key = key
        panel = tab.panel
        project = session.projectID
    }

    /// The props the tab was opened with: they win over every level.
    public var tabProps: [String: JSONValue]? {
        store.session(key.session)?.panelTabs?.first { $0.id == key.tab }?.props
    }

    public func load() async {
        do {
            guard let info = try await store.listPanels(session: key.session).first(where: { $0.name == panel }) else {
                phase = .missing
                return
            }
            let scope: PanelSettingsPresentation.Scope = info.source == .project ? .project(project) : .hostPanel(in: project)
            phase = .loaded(info, PanelSettingsModel(store: store, scope: scope, listsHostPanels: false, session: key.session))
        } catch {
            phase = .failed(error)
        }
    }
}
