import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// The connection staged (pending) attachments go over (#908); nil without a daemon link.
    public var attachmentTransport: (any AttachmentTransport)? { client }

    /// `attachment.derive` (#271): stored image `id` of `agent` at `imageSize`, stored beside it. A remote daemon admits it
    /// only under the agent's session topic (`send(_:holdingTopicOf:)`).
    public func deriveAttachment(agent: AgentID, id: AttachmentID, imageSize: ImageSizePreset) async throws -> AttachmentInfo {
        let request = Request.attachmentDerive(AttachmentDeriveParams(agentID: agent, id: id, imageSize: imageSize))
        switch try await send(request, holdingTopicOf: sessionID(forAgent: agent)) {
        case .attachment(let info): return info
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `request` with `session`'s topic held around it: a remote daemon admits session-scoped requests only under the
    /// topic (#319, #271). Counted (no `sub`/`unsub` while another hold has it; local stores send none), released on every
    /// exit. nil session: sent as is.
    func send(_ request: Request, holdingTopicOf session: SessionID?) async throws -> Response {
        guard let session else { return try await send(request) }
        await followSession(session)
        do {
            let response = try await send(request)
            await unfollowSession(session)
            return response
        } catch {
            await unfollowSession(session)
            throw error
        }
    }
}
