import PercolatorClient
import PercolatorProtocol

/// One window's New Agent drafts (#1454), one per session: a dismissed one is kept, dropped with its session (gone or
/// archived), its host or the window. A dropped draft discards what it staged (ADR 0021).
@MainActor public final class NewAgentDrafts {
    public private(set) var drafts: [SessionID: NewSessionDraft] = [:]

    public init() {}

    /// The session's draft, made when there is none (or its host's store was replaced). One whose create is in flight is the
    /// agent starting: it is left to finish and a blank one takes its place.
    public func draft(in session: Session, on host: HostRef, source: any NewSessionSource) -> NewSessionDraft {
        if let kept = drafts[session.id], !kept.isCreating, kept.reads(source) { return kept }
        drop(session.id)
        let made = NewSessionDraft(host: host, project: session.projectID, session: session.id, source: source)
        drafts[session.id] = made
        return made
    }

    /// `host`'s sessions as they are now: the drafts of the others there go.
    public func prune(on host: HostRef, keeping sessions: [Session]) {
        guard !drafts.isEmpty else { return }
        let live = Set(sessions.filter { $0.status != .archived }.map(\.id))
        for (id, draft) in drafts where draft.host == host && !live.contains(id) { drop(id) }
    }

    /// The hosts still known: the others' drafts go.
    public func prune(hosts: Set<HostRef>) {
        for (id, draft) in drafts where !hosts.contains(draft.host) { drop(id) }
    }

    private func drop(_ session: SessionID) {
        guard let gone = drafts.removeValue(forKey: session), !gone.isCreating else { return }
        Task { await gone.close() }
    }
}
