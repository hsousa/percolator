import Foundation
import PercolatorProtocol

extension DaemonClient {
    /// One side of a changed file (#1153): its size, and its bytes unless `sizeOnly` or over `DiffBlob.maxBytes`. `notFound`
    /// when the file has no changes or no such side; a remote daemon answers only once the session's topic is joined.
    public func diffBlob(session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool) async throws -> DiffBlob {
        switch try await request(.diffBlob(DiffBlobParams(sessionID: session, path: path, side: side, sizeOnly: sizeOnly))) {
        case .diffBlob(let blob): return blob
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }
}
