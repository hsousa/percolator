import PercolatorProtocol

extension StateStore {
    /// Records `ProjectCloner`'s running and ended clones and publishes `project.clones`, only when they changed (#1726).
    /// Never persisted.
    func setProjectClones(_ value: [ProjectClone]) {
        guard value != projectClones else { return }
        projectClones = value
        publishNotice(.projectClones(ProjectClones(clones: value)))
    }

    /// Project requests of unarchived sessions other than `excluded` (#1732).
    func pendingProjectRequestCount(excluding excluded: SessionID) -> Int {
        snapshot.sessions.reduce(0) { $0 + ($1.id == excluded || $1.status == .archived ? 0 : $1.projectRequests?.count { $0.state != .answered } ?? 0) }
    }
}
