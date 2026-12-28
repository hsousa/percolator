import Observation
import PercolatorClient
import PercolatorProtocol

/// Page notes of one window's browser tabs (#1646): a notes mode per tab, and the agent last viewed per session, who a
/// tab's notes go to when nobody was picked. Memory only, for the shown host.
@MainActor @Observable
public final class PageNotesModels {
    private struct Entry {
        let model: BrowserNotesModel
        /// The model asks it: another one (re-paired, a new route) needs another model.
        let store: DaemonStore
    }

    /// By tab, the newest store's last. The one before stays: a view on its way out still asks for it.
    @ObservationIgnored private var models: [BrowserTabID: [Entry]] = [:]
    /// +1 when models go: a view that shows one asks again.
    private var drops = 0
    private var viewed: [String: AgentID] = [:]

    public init() {}

    public var isEmpty: Bool { models.isEmpty }

    /// Notes mode of a tab in this window, kept (its message too) while the tab lives.
    public func model(for key: BrowserTabKey, store: DaemonStore) -> BrowserNotesModel {
        _ = drops
        let known = models[key.tab] ?? []
        if let entry = known.first(where: { $0.store === store }) { return entry.model }
        let model = BrowserNotesModel(key: key, source: store, topic: SessionTopic(store, session: key.session))
        if let old = known.last { model.message = old.model.message }
        models[key.tab] = known.suffix(1) + [Entry(model: model, store: store)]
        return model
    }

    /// The agent whose tab this window last showed or focused in `session`; `selection`: what it shows there now.
    public func lastViewedAgent(in session: Session, selection: SurfaceSelection) -> AgentID? {
        if let agent = viewed[session.id.description] { return agent }
        // Shown since the window opened, never chosen.
        return LayoutRegion.allCases.lazy.compactMap { region in
            if case .agent(let id)? = selection[region] { id } else { nil }
        }.first
    }

    /// `old` and `new`: the window's state before and after a change.
    public func sceneChanged(from old: ClientSceneState, to new: ClientSceneState) {
        for (session, selection) in new.selections where old.selections[session] != selection {
            for region in LayoutRegion.allCases {
                guard case .agent(let id)? = selection[region], old.selections[session]?[region] != selection[region] else { continue }
                viewed[session] = id
            }
        }
        for (session, surface) in new.focus where old.focus[session] != surface {
            if case .agent(let id) = surface { viewed[session] = id }
        }
    }

    /// Drops the modes of tabs that are gone. A dropped one saves what was typed first.
    public func retain(tabs: Set<BrowserTabID>) {
        let gone = models.filter { !tabs.contains($0.key) }
        guard !gone.isEmpty else { return }
        for (tab, entries) in gone {
            for entry in entries { entry.model.deactivate() }
            models[tab] = nil
        }
        drops += 1
    }

    /// Another host: its ids are another daemon's.
    public func removeAll() {
        retain(tabs: [])
        viewed.removeAll()
    }
}
