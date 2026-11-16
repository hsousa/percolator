import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `project.emptyWorktreePool` (#750): trashes every free slot of the project's pool; answers the counts after (the
    /// project upsert carrying them arrives as an event). Plain request; throws `ProtocolError`.
    public func emptyWorktreePool(_ id: ProjectID) async throws -> WorktreePoolCounts {
        guard case .worktreePool(let counts) = try await send(.projectEmptyWorktreePool(ProjectTarget(projectID: id))) else {
            throw ClientError.unexpectedResponse
        }
        return counts
    }
}
