import PercolatorProtocol

/// What a browser tab says of its unsent notes (#1644): the notes themselves are `TabNotesService`'s.
extension StateStore {
    /// The agent the person picked for the tab's notes, nil for the default. Unknown tab `notFound`.
    func setBrowserNotesAgent(_ agent: AgentID?, of id: BrowserTabID) throws {
        guard try updateTab(id, { $0.notesAgent = agent }) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(id)")
        }
    }

    /// How many unsent notes the tab holds (`TabNotesService` alone sets it); false when the tab is gone.
    func setBrowserNoteCount(_ count: Int, of id: BrowserTabID) -> Bool {
        (try? updateTab(id) { $0.noteCount = count > 0 ? count : nil }) ?? false
    }

    /// Every tab's count as the notes loaded at startup have it: a crash may have come between a note and its count.
    /// Those in `unreadable` keep what they have.
    func setBrowserNoteCounts(_ counts: [BrowserTabID: Int], except unreadable: Set<BrowserTabID>) {
        for tab in projects.flatMap({ sessions(in: $0.id) }).flatMap({ $0.browserTabs ?? [] }) where !unreadable.contains(tab.id) {
            _ = setBrowserNoteCount(counts[tab.id] ?? 0, of: tab.id)
        }
    }

    private func updateTab(_ id: BrowserTabID, _ mutate: (inout BrowserTab) -> Void) throws -> Bool {
        guard let session = session(containingBrowserTab: id), let index = session.browserTabs?.firstIndex(where: { $0.id == id }),
              var changed = session.browserTabs?[index] else { return false }
        mutate(&changed)
        try updateSession(session.id) { [changed] in $0.browserTabs?[index] = changed }
        return true
    }
}

/// What a simulator tab says of its unsent notes (#1648).
extension StateStore {
    /// The agent the person picked for the tab's notes, nil for the default. Unknown tab `notFound`.
    func setSimulatorNotesAgent(_ agent: AgentID?, of id: SimulatorTabID) throws {
        guard try updateTab(id, { $0.notesAgent = agent }) else {
            throw ProtocolError(code: .notFound, message: "No such simulator tab \(id)")
        }
    }

    /// How many unsent notes the tab holds (`TabNotesService` alone sets it); false when the tab is gone.
    func setSimulatorNoteCount(_ count: Int, of id: SimulatorTabID) -> Bool {
        (try? updateTab(id) { $0.noteCount = count > 0 ? count : nil }) ?? false
    }

    /// Every tab's count as the notes loaded at startup have it: a crash may have come between a note and its count.
    /// Those in `unreadable` keep what they have.
    func setSimulatorNoteCounts(_ counts: [SimulatorTabID: Int], except unreadable: Set<SimulatorTabID>) {
        for tab in projects.flatMap({ sessions(in: $0.id) }).flatMap({ $0.simulatorTabs ?? [] }) where !unreadable.contains(tab.id) {
            _ = setSimulatorNoteCount(counts[tab.id] ?? 0, of: tab.id)
        }
    }

    private func updateTab(_ id: SimulatorTabID, _ mutate: (inout SimulatorTab) -> Void) throws -> Bool {
        guard let session = session(containingSimulatorTab: id), let index = session.simulatorTabs?.firstIndex(where: { $0.id == id }),
              var changed = session.simulatorTabs?[index] else { return false }
        mutate(&changed)
        try updateSession(session.id) { [changed] in $0.simulatorTabs?[index] = changed }
        return true
    }
}
