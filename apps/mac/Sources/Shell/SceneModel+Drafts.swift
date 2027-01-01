import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// New Session's drafts (#866).
extension SceneModel {
    /// This window's draft on `host` for the request, made on `source` when there is none (or its store was replaced).
    /// Its project: the request's, else a kept non-blank draft's, else `fallback` (what the window shows), else the
    /// kept draft's, else the first. Nil without any project.
    func newSessionDraft(
        on host: HostRef, source: any NewSessionSource, for request: NewSessionRequest, fallback: ProjectID?
    ) -> NewSessionDraft? {
        let projects = Set(source.projects.map(\.id))
        if request.prompt.isEmpty,
           let back = refusedDrafts.take(on: host, source: source, requested: request.project, over: newSessionDrafts[host]) {
            if let blank = newSessionDrafts[host], !blank.isCreating { Task { await blank.close() } }
            newSessionDrafts[host] = back
        }
        // A draft whose create is in flight is the session starting: reopening starts a blank one and leaves it to finish.
        if let kept = newSessionDrafts[host], !kept.isCreating, kept.reads(source), projects.contains(kept.projectID) {
            if let project = request.project ?? (kept.isBlank ? fallback : nil) { kept.setProject(project) }
            kept.seed(request.prompt)
            return kept
        }
        guard let project = [request.project, fallback, source.projects.first?.id].compactMap(\.self).first(where: projects.contains)
        else { return nil }
        if let replaced = newSessionDrafts[host], !replaced.isCreating { Task { await replaced.close() } }  // its store went: what it staged goes (#908)
        let draft = NewSessionDraft(host: host, project: project, source: source)
        draft.seed(request.prompt)
        newSessionDrafts[host] = draft
        return draft
    }

    /// Keeps the New Session drafts `keep` accepts; a dropped one discards the files it staged (#908).
    func dropNewSessionDrafts(keeping keep: ((key: HostRef, value: NewSessionDraft)) -> Bool) {
        for entry in newSessionDrafts where !keep(entry) { Task { await entry.value.close() } }
        newSessionDrafts = newSessionDrafts.filter(keep)
        refusedDrafts.prune { keep((key: $0.host, value: $0)) }
    }
}
