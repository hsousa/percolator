import Foundation
import PercolatorProtocol

extension DaemonClient {
    /// One side of a changed file (#1153) in `target`'s diff: its size, and its bytes unless `sizeOnly` or over
    /// `DiffBlob.maxBytes`. `notFound` when the file has no changes or no such side; a remote daemon answers only once the
    /// session's topic is joined.
    public func diffBlob(
        session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget = .live(.session)
    ) async throws -> DiffBlob {
        let params = DiffBlobParams(sessionID: session, path: path, side: side, sizeOnly: sizeOnly, scope: target.scope, commit: target.commit)
        switch try await request(.diffBlob(params)) {
        case .diffBlob(let blob): return blob
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// One commit of the session's list as a summary of its own changes (#1154); `notFound` for a commit not in the list.
    public func diffCommit(session: SessionID, sha: String) async throws -> DiffSummary {
        switch try await request(.diffCommit(DiffCommitParams(sessionID: session, sha: sha))) {
        case .diffSummary(let summary): return summary
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }
}
