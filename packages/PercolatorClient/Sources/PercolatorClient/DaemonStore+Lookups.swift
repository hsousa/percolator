import Foundation
import PercolatorProtocol

/// Plain read requests (moved out of the class body for its length limit).
extension DaemonStore {
    /// The project's local branches and the base a new worktree starts from.
    public func projectBranches(_ projectID: ProjectID) async throws -> ProjectBranches {
        guard case .branches(let branches) = try await send(.projectBranches(ProjectBranchesParams(projectID: projectID))) else { throw ClientError.unexpectedResponse }
        return branches
    }

    /// Preview of a link (`link.preview`); plain request. Throws `ProtocolError` (`previewUnavailable` when no provider has one).
    public func linkPreview(_ url: URL) async throws -> LinkPreview {
        guard case .linkPreview(let preview) = try await send(.linkPreview(LinkPreviewParams(url: url.absoluteString))) else { throw ClientError.unexpectedResponse }
        return preview
    }
}
