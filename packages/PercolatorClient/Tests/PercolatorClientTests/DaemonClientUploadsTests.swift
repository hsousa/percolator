import Foundation
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorClient

/// `AttachmentUploads` over a real `DaemonClient` and an in-memory daemon: what reaches the wire (the fakes hid that a
/// cancelled task's request is refused), and how a dropped link and a stray inbound upload frame are handled.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonClientUploadsTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")

    /// A daemon that answers `begin` with upload 9 (after `holdBegin` is cleared) and never answers `finish` unless told.
    final class Daemon: Sendable {
        let requests = Mutex<[Request]>([])
        let holdBegin = Mutex(false)
        let answerFinish = Mutex(false)

        func sawCancel(_ id: UInt32) -> Bool {
            requests.withLock { $0.contains(.attachmentCancel(AttachmentUploadTarget(uploadID: id))) }
        }

        func run(_ end: LoopbackTransport, before: Frame? = nil) {
            Task {
                do {
                    if let before { try await end.send(before) }
                    for try await frame in end.frames {
                        guard case let .request(id, request)? = try? Envelope(frame: frame) else { continue }
                        requests.withLock { $0.append(request) }
                        try await answer(id, request, on: end)
                    }
                } catch {}
            }
        }

        private func answer(_ id: UInt64, _ request: Request, on end: LoopbackTransport) async throws {
            switch request {
            case .attachmentBegin:
                Task {
                    while self.holdBegin.withLock({ $0 }) { do { try await Task.sleep(for: .milliseconds(1)) } catch { break } }
                    try? await end.send(Envelope.response(id: id, .attachmentUpload(AttachmentUpload(uploadID: 9))).frame())
                }
            case .attachmentFinish:
                if answerFinish.withLock({ $0 }) {
                    let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a", kind: .file, mimeType: "x/y", size: 1)
                    try await end.send(Envelope.response(id: id, .attachment(info)).frame())
                }
            default:
                try await end.send(Envelope.response(id: id, .accepted).frame())
            }
        }
    }

    static func connect(before: Frame? = nil) async -> (DaemonClient, Daemon, LoopbackTransport) {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let daemon = Daemon()
        daemon.run(serverEnd, before: before)
        return (await DaemonClient.open(transport: clientEnd), daemon, clientEnd)
    }

    @Test func cancelMidUploadReachesTheDaemon() async {
        let (client, daemon, _) = await Self.connect()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { client })
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        // The upload is parked waiting for `finish`'s answer.
        await poll { daemon.requests.withLock { $0.contains { if case .attachmentFinish = $0 { true } else { false } } } }
        uploads.cancel(token)
        await poll { daemon.sawCancel(9) }
        #expect(uploads.states[token] == nil)
        await client.close()
    }

    @Test func cancelWhileBeginIsInFlightCancelsTheUploadOnceTheIdIsKnown() async {
        let (client, daemon, _) = await Self.connect()
        daemon.holdBegin.withLock { $0 = true }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { client })
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { daemon.requests.withLock { !$0.isEmpty } }
        uploads.cancel(token)
        #expect(!daemon.sawCancel(9))
        daemon.holdBegin.withLock { $0 = false }
        await poll { daemon.sawCancel(9) }
        #expect(uploads.states[token] == nil)
        await client.close()
    }

    @Test func aDroppedLinkIsAConnectionLoss() async {
        let (client, _, end) = await Self.connect()
        end.cancel()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { client })
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { uploads.states[token] == .failed(.connectionLost) }
    }

    @Test func aClosedClientIsAConnectionLoss() async {
        let (client, _, _) = await Self.connect()
        await client.close()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { client })
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { uploads.states[token] == .failed(.connectionLost) }
    }

    @Test func anInboundUploadFrameIsDroppedAndTheLinkStaysUsable() async throws {
        let stray = UploadChunk(uploadID: 1, offset: 0, bytes: Data([1])).frame()
        let (client, daemon, _) = await Self.connect(before: stray)
        daemon.answerFinish.withLock { $0 = true }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { client })
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { if case .ready? = uploads.states[token] { true } else { false } }
        #expect(await !client.isClosed)
        await client.close()
    }

    @Test func pendingFormsReachTheWire() async throws {
        let (client, daemon, _) = await Self.connect()
        let app = ProjectID(host: HostID(rawValue: "t"), local: "p1"), site = ProjectID(host: HostID(rawValue: "t"), local: "p2")
        _ = try await client.beginAttachment(agent: Self.agent, name: "a", mimeType: "x/y", size: 1, projectID: app)
        try await client.movePendingAttachments(agent: Self.agent, from: app, to: site)
        try await client.discardPendingAttachments(agent: Self.agent, project: site)
        let seen = daemon.requests.withLock { $0 }
        #expect(seen.contains(.attachmentBegin(AttachmentBeginParams(agentID: Self.agent, name: "a", mimeType: "x/y", size: 1, projectID: app))))
        #expect(seen.contains(.attachmentMovePending(AttachmentMovePendingParams(agentID: Self.agent, fromProjectID: app, toProjectID: site))))
        #expect(seen.contains(.attachmentDiscardPending(AttachmentDiscardPendingParams(projectID: site, agentID: Self.agent))))
        await client.close()
    }
}
