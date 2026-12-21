import Foundation
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientAttachmentsTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
    static let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a", kind: .file, mimeType: "x/y", size: 1)

    final class Log: Sendable {
        let requests = Mutex<[Request]>([])
        let chunks = Mutex<[UploadChunk]>([])
    }

    /// A server answering each request from `answer` and recording upload chunks.
    static func serve(_ answer: @escaping @Sendable (Request) -> Response) async -> (DaemonClient, Log, LoopbackTransport) {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let log = Log()
        Task {
            do {
                for try await frame in serverEnd.frames {
                    if let chunk = UploadChunk(frame: frame) { log.chunks.withLock { $0.append(chunk) }; continue }
                    guard case let .request(id, request)? = try? Envelope(frame: frame) else { continue }
                    log.requests.withLock { $0.append(request) }
                    try await serverEnd.send(Envelope.response(id: id, answer(request)).frame())
                }
            } catch {}
        }
        return (await DaemonClient.open(transport: clientEnd), log, clientEnd)
    }

    @Test func requestsAndChunksMapToTheWire() async throws {
        let (client, log, _) = await Self.serve { request in
            switch request {
            case .attachmentBegin: .attachmentUpload(AttachmentUpload(uploadID: 9))
            case .attachmentFinish: .attachment(Self.info)
            case .attachmentRead: .attachmentData(AttachmentData(info: Self.info, data: Data([1])))
            default: .accepted
            }
        }
        #expect(try await client.beginAttachment(agent: Self.agent, name: "a", mimeType: "x/y", size: 1) == 9)
        try await client.sendAttachmentChunk(UploadChunk(uploadID: 9, offset: 0, bytes: Data([1])))
        #expect(try await client.finishAttachment(9) == Self.info)
        try await client.cancelAttachment(9)
        #expect(try await client.readAttachment(agent: Self.agent, id: Self.info.id).data == Data([1]))
        try await client.prompt("", attachments: [PromptAttachment(number: 1, id: Self.info.id)], to: Self.agent)
        #expect(log.chunks.withLock { $0 } == [UploadChunk(uploadID: 9, offset: 0, bytes: Data([1]))])
        #expect(log.requests.withLock { $0 }.map(\.method) == ["attachment.begin", "attachment.finish", "attachment.cancel", "attachment.read", "agent.prompt"])
        #expect(log.requests.withLock { $0 }.last == .agentPrompt(AgentPromptParams(agentID: Self.agent, text: "", attachments: [PromptAttachment(number: 1, id: Self.info.id)])))
        await client.close()
    }

    /// #1512: where a message goes rides its request; a plain Send now says nothing (older daemons know no other).
    @Test func aDeliveryRidesThePromptAndSendNow() async throws {
        let (client, log, _) = await Self.serve { _ in .accepted }
        try await client.prompt("hi", attachments: [], delivery: .afterTurn, to: Self.agent)
        try await client.queueSendNow(agent: Self.agent, id: "q", deliver: true)
        try await client.queueSendNow(agent: Self.agent, id: "q")
        #expect(log.requests.withLock { $0 }.suffix(3) == [
            .agentPrompt(AgentPromptParams(agentID: Self.agent, text: "hi", delivery: .afterTurn)),
            .agentQueueSendNow(QueuedPromptTarget(agentID: Self.agent, id: "q", deliver: true)),
            .agentQueueSendNow(QueuedPromptTarget(agentID: Self.agent, id: "q")),
        ])
        await client.close()
    }

    @Test func refusalsThrowTheProtocolErrorAndAClosedClientThrowsConnectionClosed() async throws {
        let (client, _, _) = await Self.serve { _ in .failure(ProtocolError(code: .attachmentTooLarge, message: "big")) }
        let error = await #expect(throws: ProtocolError.self) { _ = try await client.beginAttachment(agent: Self.agent, name: "a", mimeType: "x", size: 1) }
        #expect(error?.code == .attachmentTooLarge)
        await client.close()
        await #expect(throws: ClientError.self) { try await client.sendAttachmentChunk(UploadChunk(uploadID: 1, offset: 0, bytes: Data())) }
    }

    /// #271: `attachment.derive` answers the stored copy; a refusal or a wrong answer throws.
    @Test func deriveMapsToTheWire() async throws {
        let (client, log, _) = await Self.serve { request in
            guard case .attachmentDerive(let params) = request else { return .accepted }
            switch params.imageSize {
            case .small: return .attachment(Self.info)
            case .medium: return .failure(ProtocolError(code: .attachmentNotFound, message: "No attachment x"))
            default: return .accepted
            }
        }
        #expect(try await client.deriveAttachment(agent: Self.agent, id: Self.info.id, imageSize: .small) == Self.info)
        await #expect(throws: ProtocolError.self) { _ = try await client.deriveAttachment(agent: Self.agent, id: Self.info.id, imageSize: .medium) }
        await #expect(throws: ClientError.unexpectedResponse) {
            _ = try await client.deriveAttachment(agent: Self.agent, id: Self.info.id, imageSize: .large)
        }
        #expect(log.requests.withLock { $0 }.first == .attachmentDerive(AttachmentDeriveParams(agentID: Self.agent, id: Self.info.id, imageSize: .small)))
        await client.close()
    }

    @Test func queueTakeReturnsItsAttachments() async throws {
        let taken = QueueTaken(text: "t", attachments: [PromptAttachment(number: 1, id: Self.info.id, info: Self.info)])
        let (client, _, _) = await Self.serve { _ in .queueTaken(taken) }
        #expect(try await client.queueTake(agent: Self.agent, id: "q") == taken)
        await client.close()
    }
}
