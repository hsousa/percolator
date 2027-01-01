import PercolatorClient
import PercolatorProtocol

/// New Session drafts whose create was refused after another took their place (reopened while it was in flight): each comes
/// back, prompt and files, the next time New Session opens with nothing written in it. Never an issue's or New Agent's.
@MainActor public final class RefusedDrafts {
    private var waiting: [NewSessionDraft] = []

    public init() {}

    /// `draft` was refused; `current` is the one New Session opens now (the same one: nothing to bring back).
    public func add(_ draft: NewSessionDraft, current: NewSessionDraft?) {
        guard draft.sessionID == nil, draft.workItem == nil, draft !== current, !waiting.contains(where: { $0 === draft }) else { return }
        waiting.append(draft)
    }

    /// The oldest one for a New Session on `host` (asked on `requested`), unless `current` holds something of the person's.
    public func take(
        on host: HostRef, source: any NewSessionSource, requested: ProjectID?, over current: NewSessionDraft?
    ) -> NewSessionDraft? {
        if let current, !current.isCreating, !current.isBlank, current.reads(source) { return nil }
        guard let index = waiting.firstIndex(where: { draft in
            draft.host == host && !draft.isCreating && draft.reads(source) && draft.project != nil
                && (requested == nil || requested == draft.projectID)
        }) else { return nil }
        return waiting.remove(at: index)
    }

    /// Keeps those `keep` accepts; the others discard what they staged.
    public func prune(keeping keep: (NewSessionDraft) -> Bool) {
        let gone = waiting.filter { !keep($0) }
        waiting.removeAll { draft in gone.contains { $0 === draft } }
        for draft in gone { Task { await draft.close() } }
    }
}
