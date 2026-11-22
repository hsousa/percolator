import Foundation
import PercolatorProtocol

/// What `AttachmentUploads` and `AttachmentPreviews` need from a connection (tests fake it).
public protocol AttachmentTransport: Sendable {
    func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64) async throws -> UInt32
    func sendAttachmentChunk(_ chunk: UploadChunk) async throws
    func finishAttachment(_ uploadID: UInt32) async throws -> AttachmentInfo
    func cancelAttachment(_ uploadID: UInt32) async throws
    func readAttachment(agent: AgentID, id: AttachmentID) async throws -> AttachmentData
    /// `attachment.derive` (#271): stored image `id` at `imageSize`, stored beside it.
    func deriveAttachment(agent: AgentID, id: AttachmentID, imageSize: ImageSizePreset) async throws -> AttachmentInfo
    /// `attachment.begin` for a pending core agent of `projectID` (#908, ADR 0021); nil = an existing agent's. Default: the
    /// plain `beginAttachment` (a fake that doesn't model pending ids).
    func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64, projectID: ProjectID?) async throws -> UInt32
    /// `attachment.movePending`: a draft that switched project moves its pending store dir (refused while an upload is open).
    func movePendingAttachments(agent: AgentID, from: ProjectID, to: ProjectID) async throws
    /// `attachment.discardPending`: a draft dropped its pending files.
    func discardPendingAttachments(agent: AgentID, project: ProjectID) async throws
}

extension AttachmentTransport {
    public func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64, projectID: ProjectID?) async throws -> UInt32 {
        try await beginAttachment(agent: agent, name: name, mimeType: mimeType, size: size)
    }

    public func movePendingAttachments(agent: AgentID, from: ProjectID, to: ProjectID) async throws { throw ClientError.unexpectedResponse }
    public func discardPendingAttachments(agent: AgentID, project: ProjectID) async throws { throw ClientError.unexpectedResponse }
}

extension DaemonClient: AttachmentTransport {
    public func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64) async throws -> UInt32 {
        try await beginAttachment(agent: agent, name: name, mimeType: mimeType, size: size, projectID: nil)
    }

    public func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64, projectID: ProjectID?) async throws -> UInt32 {
        let params = AttachmentBeginParams(agentID: agent, name: name, mimeType: mimeType, size: size, projectID: projectID)
        switch try await request(.attachmentBegin(params)) {
        case .attachmentUpload(let upload): return upload.uploadID
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func sendAttachmentChunk(_ chunk: UploadChunk) async throws {
        try await sendUploadFrame(chunk.frame())
    }

    public func finishAttachment(_ uploadID: UInt32) async throws -> AttachmentInfo {
        switch try await request(.attachmentFinish(AttachmentUploadTarget(uploadID: uploadID))) {
        case .attachment(let info): return info
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func cancelAttachment(_ uploadID: UInt32) async throws {
        try await expectAccepted(.attachmentCancel(AttachmentUploadTarget(uploadID: uploadID)))
    }

    public func movePendingAttachments(agent: AgentID, from: ProjectID, to: ProjectID) async throws {
        try await expectAccepted(.attachmentMovePending(AttachmentMovePendingParams(agentID: agent, fromProjectID: from, toProjectID: to)))
    }

    public func discardPendingAttachments(agent: AgentID, project: ProjectID) async throws {
        try await expectAccepted(.attachmentDiscardPending(AttachmentDiscardPendingParams(projectID: project, agentID: agent)))
    }

    public func readAttachment(agent: AgentID, id: AttachmentID) async throws -> AttachmentData {
        switch try await request(.attachmentRead(AttachmentReadParams(agentID: agent, id: id))) {
        case .attachmentData(let data): return data
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func deriveAttachment(agent: AgentID, id: AttachmentID, imageSize: ImageSizePreset) async throws -> AttachmentInfo {
        switch try await request(.attachmentDerive(AttachmentDeriveParams(agentID: agent, id: id, imageSize: imageSize))) {
        case .attachment(let info): return info
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }
}
