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
}

extension DaemonClient: AttachmentTransport {
    public func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64) async throws -> UInt32 {
        switch try await request(.attachmentBegin(AttachmentBeginParams(agentID: agent, name: name, mimeType: mimeType, size: size))) {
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
