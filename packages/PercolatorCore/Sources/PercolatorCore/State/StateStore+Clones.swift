import PercolatorProtocol

extension StateStore {
    /// Records `ProjectCloner`'s running and ended clones and publishes `project.clones`, only when they changed (#1726).
    /// Never persisted.
    func setProjectClones(_ value: [ProjectClone]) {
        guard value != projectClones else { return }
        projectClones = value
        publishNotice(.projectClones(ProjectClones(clones: value)))
    }
}
