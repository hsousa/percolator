import PercolatorProtocol

/// What a window follows of one store to see sessions archived anywhere (#1381: another client, another window): which
/// sessions exist, which are archived (with their projects), and whether the store is connected. Read only through the
/// narrow reads `sessionIDs` and `archivedSessionProjects`, so a session's ordinary updates never wake its reader.
public struct ArchiveWatch: Equatable, Sendable {
    public let store: ObjectIdentifier
    public let isConnected: Bool
    public let sessions: Set<SessionID>
    public let archived: [SessionID: ProjectID]

    public init(store: ObjectIdentifier, isConnected: Bool, sessions: Set<SessionID>, archived: [SessionID: ProjectID]) {
        self.store = store
        self.isConnected = isConnected
        self.sessions = sessions
        self.archived = archived
    }

    @MainActor public init(_ store: DaemonStore) {
        let connected = if case .connected = store.connection { true } else { false }
        self.init(
            store: ObjectIdentifier(store), isConnected: connected, sessions: store.sessionIDs,
            archived: store.archivedSessionProjects)
    }

    /// The sessions that went from live in `old` to archived here, with their projects. Only between two connected reads
    /// of the same store: a host switch or a first connect lists sessions archived long ago, and an archived session
    /// opened on purpose (project page history) must stay shown. A reconnect compares with the last read connected
    /// before it (pass that as `old`), so a session archived while disconnected counts.
    public func newlyArchived(since old: ArchiveWatch) -> [(session: SessionID, project: ProjectID)] {
        guard old.store == store, old.isConnected, isConnected else { return [] }
        return archived
            .filter { old.sessions.contains($0.key) && old.archived[$0.key] == nil }
            .map { (session: $0.key, project: $0.value) }
            .sorted { $0.session.description < $1.session.description }
    }
}
