import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorClient

final class FakeAttachmentTransport: AttachmentTransport {
    struct Recorded {
        var begins: [AttachmentBeginParams] = []
        var chunks: [UploadChunk] = []
        var finishes: [UInt32] = []
        var cancels: [UInt32] = []
        var reads: [AttachmentID] = []
        var derives: [AttachmentDeriveParams] = []
        var moves: [AttachmentMovePendingParams] = []
        var discards: [AttachmentDiscardPendingParams] = []
    }
    let recorded = Mutex(Recorded())
    let beginErrors = Mutex<[any Error]>([])
    let chunkError = Mutex<(any Error)?>(nil)
    let finishResult = Mutex<Result<AttachmentInfo, any Error>?>(nil)
    let readResults = Mutex<[AttachmentID: Result<AttachmentData, any Error>]>([:])
    /// Answers per (source id, preset); unset → `attachmentNotFound`.
    let deriveResults = Mutex<[String: Result<AttachmentInfo, any Error>]>([:])
    let holdDerives = Mutex(false)
    let holdChunks = Mutex(false)
    let holdCancels = Mutex(false)
    private let nextID = Mutex<UInt32>(1)

    func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64) async throws -> UInt32 {
        try await beginAttachment(agent: agent, name: name, mimeType: mimeType, size: size, projectID: nil)
    }

    func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64, projectID: ProjectID?) async throws -> UInt32 {
        try Task.checkCancellation() // like DaemonClient.request: a cancelled task is refused
        recorded.withLock {
            $0.begins.append(AttachmentBeginParams(agentID: agent, name: name, mimeType: mimeType, size: size, projectID: projectID))
        }
        if let error = beginErrors.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { throw error }
        return nextID.withLock { defer { $0 += 1 }; return $0 }
    }

    func sendAttachmentChunk(_ chunk: UploadChunk) async throws {
        try Task.checkCancellation() // like DaemonClient.request: a cancelled task is refused
        while holdChunks.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        if let error = chunkError.withLock({ $0 }) { throw error }
        recorded.withLock { $0.chunks.append(chunk) }
    }

    func finishAttachment(_ uploadID: UInt32) async throws -> AttachmentInfo {
        try Task.checkCancellation() // like DaemonClient.request: a cancelled task is refused
        recorded.withLock { $0.finishes.append(uploadID) }
        if let result = finishResult.withLock({ $0 }) { return try result.get() }
        let bytes = recorded.withLock { $0.chunks.filter { $0.uploadID == uploadID }.reduce(Data()) { $0 + $1.bytes } }
        let begin = recorded.withLock { $0.begins[Int(uploadID) - 1] }
        return AttachmentInfo(id: AttachmentID(hashing: bytes), name: begin.name, kind: .file, mimeType: begin.mimeType, size: Int64(bytes.count))
    }

    func cancelAttachment(_ uploadID: UInt32) async throws {
        try Task.checkCancellation() // like DaemonClient.request: a cancelled task is refused
        while holdCancels.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        recorded.withLock { $0.cancels.append(uploadID) }
    }

    func readAttachment(agent: AgentID, id: AttachmentID) async throws -> AttachmentData {
        try Task.checkCancellation() // like DaemonClient.request: a cancelled task is refused
        recorded.withLock { $0.reads.append(id) }
        guard let result = readResults.withLock({ $0[id] }) else { throw ProtocolError(code: .attachmentNotFound, message: "No attachment \(id.rawValue)") }
        return try result.get()
    }

    let moveError = Mutex<(any Error)?>(nil)

    func movePendingAttachments(agent: AgentID, from: ProjectID, to: ProjectID) async throws {
        try Task.checkCancellation()
        recorded.withLock { $0.moves.append(AttachmentMovePendingParams(agentID: agent, fromProjectID: from, toProjectID: to)) }
        if let error = moveError.withLock({ $0 }) { throw error }
    }

    func discardPendingAttachments(agent: AgentID, project: ProjectID) async throws {
        try Task.checkCancellation()
        recorded.withLock { $0.discards.append(AttachmentDiscardPendingParams(projectID: project, agentID: agent)) }
    }

    static func deriveKey(_ id: AttachmentID, _ preset: ImageSizePreset) -> String { "\(id.rawValue)/\(preset.rawValue)" }

    func deriveAttachment(agent: AgentID, id: AttachmentID, imageSize: ImageSizePreset) async throws -> AttachmentInfo {
        try Task.checkCancellation()
        recorded.withLock { $0.derives.append(AttachmentDeriveParams(agentID: agent, id: id, imageSize: imageSize)) }
        while holdDerives.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        guard let result = deriveResults.withLock({ $0[Self.deriveKey(id, imageSize)] }) else {
            throw ProtocolError(code: .attachmentNotFound, message: "No attachment \(id.rawValue)")
        }
        return try result.get()
    }
}

/// Re-checks `condition` every millisecond (for state outside Observation, e.g. a `Mutex`); the suite's time limit bounds it.
@MainActor func poll(_ condition: @MainActor () -> Bool) async {
    while !condition() { do { try await Task.sleep(for: .milliseconds(1)) } catch { break } }
}
