import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// One Claude project file a trust review lists, now and as last approved (#744). Read on demand, never mirrored.
    public func projectTrustFile(_ id: ProjectID, file: String) async throws -> TrustFile {
        guard case .trustFile(let file) = try await send(.projectTrustFile(TrustFileParams(projectID: id, file: file))) else {
            throw ClientError.unexpectedResponse
        }
        return file
    }
}
