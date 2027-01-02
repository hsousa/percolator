import Foundation
import PercolatorProtocol

/// Cloning into a project (#1726). `projectClones` is the host's list; a clone goes on whoever watches.
extension DaemonStore {
    /// The daemon clones (275); Clone is hidden otherwise.
    public var supportsClone: Bool { supports(method: "project.clone") }

    /// Starts cloning `url` into a folder of `parent` on the host (`project.clone`); answers as git starts. Throws the
    /// daemon's reason for an address or destination it won't take. Nobody is asked anything on the host.
    public func cloneProject(url: String, parent: String, space: SpaceID? = nil) async throws -> ProjectClone {
        guard case .projectClone(let clone) = try await send(.projectClone(ProjectCloneParams(url: url, parent: parent, space: space))) else {
            throw ClientError.unexpectedResponse
        }
        // The answer may come before the list that has it.
        if !projectClones.contains(where: { $0.id == clone.id }) { projectClones.append(clone) }
        return clone
    }

    /// Stops a running clone, leaving nothing of it, or forgets one that ended (`project.cancelClone`).
    public func cancelClone(_ id: String) async throws {
        guard case .accepted = try await send(.projectCancelClone(ProjectCloneTarget(id: id))) else { throw ClientError.unexpectedResponse }
    }

    /// Calls `ended` once, when clone `id` has: with the clone, or nil when it was cancelled. One that was lost
    /// with its daemon ends as failed, `interrupted`. At once when it already has. Kept over a lost connection.
    public func followClone(_ id: String, ended: @escaping @MainActor (ProjectClone?) -> Void) {
        cloneFollowers[id, default: []].append(ended)
        tellCloneFollowers()
    }

    /// Before `epoch` is the welcome's. A clone never outlives its daemon: one that ran and that another run of it doesn't
    /// know is gone, maybe with files left behind.
    func adoptClones(_ welcome: Welcome) {
        let clones = welcome.snapshot.projectClones
        if epoch != welcome.epoch {
            for var lost in projectClones where lost.isRunning && !clones.contains(where: { $0.id == lost.id }) {
                (lost.phase, lost.percent, lost.failure) = (.failed, nil, ProjectCloneFailure(kind: .interrupted, leftFiles: true))
                for ended in cloneFollowers.removeValue(forKey: lost.id) ?? [] { ended(lost) }
            }
        }
        projectClones = clones
    }

    func tellCloneFollowers() {
        for id in Array(cloneFollowers.keys) {
            let clone = projectClones.first { $0.id == id }
            guard clone?.isRunning != true else { continue }
            for ended in cloneFollowers.removeValue(forKey: id) ?? [] { ended(clone) }
        }
    }
}
