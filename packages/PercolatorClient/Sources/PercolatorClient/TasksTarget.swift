import PercolatorProtocol

extension Session {
    /// The agent the Tasks entries act on (the Mac's toolbar item, Show Tasks on both apps), from the session's agent ids
    /// in order: the agent of the focused agent or tasks tab (iOS: what its compact column shows first, #926), else of
    /// main's selected one, else the first.
    public static func tasksAgent(of agents: [AgentID], selection: SurfaceSelection, focus: Surface? = nil) -> AgentID? {
        func agent(of surface: Surface?) -> AgentID? {
            switch surface {
            case .agent(let id)?, .tasks(let id)?: agents.contains(id) ? id : nil
            default: nil
            }
        }
        return agent(of: focus) ?? agent(of: selection.main) ?? agents.first
    }
}

extension TasksGating {
    /// The Tasks tab is offered for an agent of `provider` (nil: not reported yet), its facts from `info`.
    public static func isOffered(provider: ProviderID?, info: (ProviderID) -> ProviderInfo?) -> Bool {
        guard let provider else { return true }
        return isEnabled(provider: info(provider))
    }
}

extension DaemonStore {
    /// The Tasks tab is offered for `agent` (Add, Show Tasks, the palette, the iOS chip): its provider has background
    /// tasks, or isn't reported yet (no flash of a missing entry).
    public func offersTasks(for agent: AgentID) -> Bool {
        TasksGating.isOffered(provider: provider(ofAgent: agent)) { providerInfo(for: $0) }
    }
}
