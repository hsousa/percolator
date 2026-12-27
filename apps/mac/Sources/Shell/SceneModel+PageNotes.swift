import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Page notes of this window's browser tabs (#1646).
extension SceneModel {
    /// Notes mode of a tab in this window, kept (its message too) while the tab lives.
    func notesModel(for key: BrowserTabKey, store: DaemonStore) -> BrowserNotesModel {
        if let model = notesModels[key.tab] { return model }
        let model = BrowserNotesModel(key: key, source: store, topic: SessionTopic(store, session: key.session))
        notesModels[key.tab] = model
        return model
    }

    /// The agent whose tab this window last showed or focused in `session`; nil: none.
    func lastViewedAgent(in session: Session) -> AgentID? {
        if let agent = viewedAgents[session.id.description] { return agent }
        // Shown since the window opened, never chosen.
        let selection = selection(in: session)
        return LayoutRegion.allCases.lazy.compactMap { region in
            if case .agent(let id)? = selection[region] { id } else { nil }
        }.first
    }

    /// `old` and `new`: this window's state before and after a change.
    func noteViewedAgents(from old: ClientSceneState, to new: ClientSceneState) {
        for (session, selection) in new.selections where old.selections[session] != selection {
            for region in LayoutRegion.allCases {
                guard case .agent(let id)? = selection[region], old.selections[session]?[region] != selection[region] else { continue }
                viewedAgents[session] = id
            }
        }
        for (session, surface) in new.focus where old.focus[session] != surface {
            if case .agent(let id) = surface { viewedAgents[session] = id }
        }
    }

    /// Drops the models of tabs that are gone. A dropped one saves what was typed first.
    func pruneNotesModels(keeping tabs: Set<BrowserTabID>) {
        for (tab, model) in notesModels where !tabs.contains(tab) {
            model.deactivate()
            notesModels[tab] = nil
        }
    }
}
