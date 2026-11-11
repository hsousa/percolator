import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `preview.open` (#475, ADR 0004): the preview tab of `session` showing `path` (as `files.read` takes it), the
    /// session's existing tab when that file is already open, in `region` (nil: the daemon's default, side). The session's
    /// topic is held around the request (a remote daemon refuses it otherwise). Plain request: the tab arrives with
    /// `session.upserted`; the answer is the tab with the daemon's stored path.
    public func openPreviewTab(session: SessionID, path: String, region: LayoutRegion?) async throws -> PreviewTab {
        let request = Request.previewOpen(PreviewOpenParams(sessionID: session, path: path, region: region))
        switch try await send(request, holdingTopicOf: session) {
        case .previewTab(let tab): return tab
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }
}
