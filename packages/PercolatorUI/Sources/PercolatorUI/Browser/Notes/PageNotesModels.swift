import Observation
import PercolatorClient
import PercolatorProtocol

/// Notes of one window's browser (#1646) and simulator tabs (#1648): a notes mode per tab, and the agent last viewed per session, who a
/// tab's notes go to when nobody was picked. Memory only, for the shown host.
@MainActor @Observable
public final class PageNotesModels {
    private struct Entry {
        let model: TabNotesModel
        /// The model asks it: another one (re-paired, a new route) needs another model.
        let store: DaemonStore
    }

    /// A tab that can hold notes.
    private enum Tab: Hashable {
        case browser(BrowserTabID), simulator(SimulatorTabID)
    }

    /// By tab, the newest store's last. The one before stays: a view on its way out still asks for it.
    @ObservationIgnored private var models: [Tab: [Entry]] = [:]
    /// +1 when models go: a view that shows one asks again.
    private var drops = 0
    private var viewed: [String: AgentID] = [:]

    public init() {}

    public var isEmpty: Bool { models.isEmpty }

    /// Notes mode of a tab in this window, kept (its message too) while the tab lives.
    public func model(for key: BrowserTabKey, store: DaemonStore) -> TabNotesModel {
        model(of: .browser(key.tab), store: store) {
            TabNotesModel(key: key, source: store, topic: SessionTopic(store, session: key.session))
        }
    }

    public func model(for key: SimulatorTabKey, store: DaemonStore) -> TabNotesModel {
        model(of: .simulator(key.tab), store: store) {
            TabNotesModel(key: key, source: store, topic: SessionTopic(store, session: key.session))
        }
    }

    private func model(of tab: Tab, store: DaemonStore, make: () -> TabNotesModel) -> TabNotesModel {
        _ = drops
        let known = models[tab] ?? []
        if let entry = known.first(where: { $0.store === store }) { return entry.model }
        let model = make()
        if let old = known.last { model.message = old.model.message }
        models[tab] = known.suffix(1) + [Entry(model: model, store: store)]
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

    /// Drops the modes of tabs that are in none of `sessions`. A dropped one saves what was typed first.
    public func retain(sessions: [Session]) {
        retain(Set(sessions.flatMap { session in
            (session.browserTabs ?? []).map { .browser($0.id) } + (session.simulatorTabs ?? []).map { .simulator($0.id) }
        }))
    }

    private func retain(_ tabs: Set<Tab>) {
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
        retain([])
        viewed.removeAll()
    }
}
