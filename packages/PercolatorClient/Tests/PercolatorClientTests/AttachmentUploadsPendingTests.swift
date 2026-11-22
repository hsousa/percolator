import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

/// A New Session draft's uploads (#908, ADR 0021): begun under the draft's project, moved with it, never re-sent when done.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentUploadsPendingTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: UUID().uuidString)
    static let app = ProjectID(host: HostID(rawValue: "t"), local: "p1")
    static let site = ProjectID(host: HostID(rawValue: "t"), local: "p2")
    static let source = UploadSource.data(Data([1, 2, 3]), name: "a.bin", mimeType: "application/octet-stream")

    @Test func aPendingUploadBeginsUnderItsProject() async {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, pendingIn: Self.app, transport: { transport })
        let token = uploads.start(Self.source)
        await poll { if case .ready? = uploads.states[token] { true } else { false } }
        #expect(transport.recorded.withLock { $0.begins.map(\.projectID) } == [Self.app])
    }

    @Test func anAgentsUploadCarriesNoProject() async {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let token = uploads.start(Self.source)
        await poll { if case .ready? = uploads.states[token] { true } else { false } }
        #expect(transport.recorded.withLock { $0.begins.map(\.projectID) } == [nil])
    }

    @Test func relocatingRestartsOnlyTheInFlightUploadsAndMovesAfterTheyStop() async throws {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, pendingIn: Self.app, transport: { transport })
        let done = uploads.start(Self.source)
        await poll { if case .ready? = uploads.states[done] { true } else { false } }
        transport.holdChunks.withLock { $0 = true }
        let running = uploads.start(.data(Data([9]), name: "b.bin", mimeType: "application/octet-stream"))
        await poll { transport.recorded.withLock { $0.begins.count == 2 } }
        var cancelsAtMove: [UInt32] = []
        let task = uploads.relocate(to: Self.site) {
            cancelsAtMove = transport.recorded.withLock { $0.cancels }
            try await transport.movePendingAttachments(agent: Self.agent, from: Self.app, to: Self.site)
        }
        transport.holdChunks.withLock { $0 = false }
        try await task.value
        // The daemon refuses a move while an upload is open: the running one was cancelled first.
        #expect(cancelsAtMove == [2])
        #expect(transport.recorded.withLock { $0.moves } == [AttachmentMovePendingParams(agentID: Self.agent, fromProjectID: Self.app, toProjectID: Self.site)])
        await poll { if case .ready? = uploads.states[running] { true } else { false } }
        let begins = transport.recorded.withLock { $0.begins }
        #expect(begins.map(\.projectID) == [Self.app, Self.app, Self.site])  // the finished one is not sent again
        #expect(uploads.projectID == Self.site)
        if case .ready? = uploads.states[done] {} else { Issue.record("the finished upload lost its chip") }
    }

    @Test func aRefusedMoveKeepsTheOldProjectAndThrows() async {
        let transport = FakeAttachmentTransport()
        transport.moveError.withLock { $0 = ProtocolError(code: .invalidRequest, message: "exists") }
        let uploads = AttachmentUploads(agent: Self.agent, pendingIn: Self.app, transport: { transport })
        let task = uploads.relocate(to: Self.site) {
            try await transport.movePendingAttachments(agent: Self.agent, from: Self.app, to: Self.site)
        }
        await #expect(throws: ProtocolError.self) { try await task.value }
        #expect(uploads.projectID == Self.app)
    }

    @Test func theMoveWaitsForTheDaemonToAnswerTheCancels() async throws {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, pendingIn: Self.app, transport: { transport })
        transport.holdChunks.withLock { $0 = true }
        transport.holdCancels.withLock { $0 = true }
        _ = uploads.start(Self.source)
        await poll { transport.recorded.withLock { $0.begins.count == 1 } }
        var cancelsAtMove: [UInt32] = []
        let task = uploads.relocate(to: Self.site) { cancelsAtMove = transport.recorded.withLock { $0.cancels } }
        transport.holdChunks.withLock { $0 = false }
        transport.holdCancels.withLock { $0 = false }
        try await task.value
        #expect(cancelsAtMove == [1])  // answered before the move went out
    }

    @Test func aTransportWithoutPendingFormsRefusesThem() async throws {
        struct Plain: AttachmentTransport {
            func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64) async throws -> UInt32 { 7 }
            func sendAttachmentChunk(_ chunk: UploadChunk) async throws {}
            func finishAttachment(_ uploadID: UInt32) async throws -> AttachmentInfo { throw CancellationError() }
            func cancelAttachment(_ uploadID: UInt32) async throws {}
            func readAttachment(agent: AgentID, id: AttachmentID) async throws -> AttachmentData { throw CancellationError() }
            func deriveAttachment(agent: AgentID, id: AttachmentID, imageSize: ImageSizePreset) async throws -> AttachmentInfo {
                throw CancellationError()
            }
        }
        let plain = Plain()
        #expect(try await plain.beginAttachment(agent: Self.agent, name: "a", mimeType: "x/y", size: 1, projectID: Self.app) == 7)
        await #expect(throws: ClientError.self) { try await plain.movePendingAttachments(agent: Self.agent, from: Self.app, to: Self.site) }
        await #expect(throws: ClientError.self) { try await plain.discardPendingAttachments(agent: Self.agent, project: Self.app) }
    }

    @Test func aStoreWithoutADaemonLinkOffersNoTransport() {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        #expect(store.attachmentTransport == nil)
    }
}
