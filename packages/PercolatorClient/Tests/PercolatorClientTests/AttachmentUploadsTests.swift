import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentUploadsTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")

    static func file(_ bytes: Int, in temp: URL, name: String = "f.bin") throws -> URL {
        let url = temp.appending(path: name)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0) }).write(to: url)
        return url
    }

    static func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "uploads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFileUploadsInChunksReportsProgressAndEndsReady() async throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let url = try Self.file(AttachmentLimits.chunkBytes * 2 + 5, in: dir, name: "shot.png")
        var fractions: [Double] = []
        transport.holdChunks.withLock { $0 = true }
        let token = uploads.start(.file(url))
        #expect(uploads.states[token] == .uploading(0))
        transport.holdChunks.withLock { $0 = false }
        await poll {
            if case .uploading(let fraction)? = uploads.states[token] { fractions.append(fraction) }
            if case .ready? = uploads.states[token] { return true } else { return false }
        }
        let chunks = transport.recorded.withLock { $0.chunks }
        #expect(chunks.map(\.offset) == [0, UInt64(AttachmentLimits.chunkBytes), UInt64(AttachmentLimits.chunkBytes * 2)])
        #expect(transport.recorded.withLock { $0.begins.first?.mimeType } == "image/png")
        #expect(fractions == fractions.sorted())
        guard case .ready(let info)? = uploads.states[token] else { Issue.record("not ready"); return }
        #expect(info.id == AttachmentID(hashing: try Data(contentsOf: url)))
    }

    @Test func overTheLimitFailsWithoutContactingTheDaemon() async throws {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        // A sparse file: 512 MiB + 1 byte on paper, nothing on disk.
        let sparse = dir.appending(path: "sparse")
        FileManager.default.createFile(atPath: sparse.path, contents: nil)
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: UInt64(AttachmentLimits.maxFileBytes) + 1)
        try handle.close()
        let token = uploads.start(.file(sparse))
        await poll { uploads.states[token] == .failed(.tooLarge) }
        try await Task.sleep(for: .milliseconds(20)) // nothing is scheduled; give a stray task the chance to show itself
        #expect(transport.recorded.withLock { $0.begins.isEmpty })
    }

    @Test func aMissingFileIsUnreadableWithoutContactingTheDaemon() async {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let token = uploads.start(.file(URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")))
        await poll { uploads.states[token] == .failed(.unreadable) }
        #expect(transport.recorded.withLock { $0.begins.isEmpty })
    }

    @Test func cancelStopsTheUploadTellsTheDaemonAndForgetsIt() async throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = FakeAttachmentTransport()
        transport.holdChunks.withLock { $0 = true }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let token = uploads.start(.file(try Self.file(10, in: dir)))
        await poll { transport.recorded.withLock { !$0.begins.isEmpty } }
        uploads.cancel(token)
        transport.holdChunks.withLock { $0 = false }
        #expect(uploads.states[token] == nil)
        #expect(uploads.source(of: token) == nil)
        await poll { transport.recorded.withLock { $0.cancels == [1] } }
        #expect(transport.recorded.withLock { $0.finishes.isEmpty })
    }

    @Test func aDroppedConnectionFailsAndRetryUploadsAgainFromTheFile() async throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = FakeAttachmentTransport()
        transport.chunkError.withLock { $0 = ClientError.connectionClosed }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let token = uploads.start(.file(try Self.file(10, in: dir)))
        await poll { uploads.states[token] == .failed(.connectionLost) }
        transport.chunkError.withLock { $0 = nil }
        uploads.retry(token)
        await poll { if case .ready? = uploads.states[token] { true } else { false } }
        #expect(transport.recorded.withLock { $0.begins.count } == 2)
    }

    @Test func noConnectionFailsAsConnectionLost() async throws {
        let uploads = AttachmentUploads(agent: Self.agent, transport: { nil })
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { uploads.states[token] == .failed(.connectionLost) }
    }

    @Test func retryOfAFileThatIsGoneIsUnreadable() async throws {
        let dir = try Self.temp()
        let transport = FakeAttachmentTransport()
        transport.chunkError.withLock { $0 = ClientError.connectionClosed }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let url = try Self.file(10, in: dir)
        let token = uploads.start(.file(url))
        await poll { uploads.states[token] == .failed(.connectionLost) }
        try FileManager.default.removeItem(at: dir)
        transport.chunkError.withLock { $0 = nil }
        uploads.retry(token)
        await poll { uploads.states[token] == .failed(.unreadable) }
    }

    @Test func daemonRefusalsMapToFailures() async throws {
        let transport = FakeAttachmentTransport()
        transport.beginErrors.withLock {
            $0 = [ProtocolError(code: .attachmentTooLarge, message: "big"), ProtocolError(code: .notFound, message: "No such agent")]
        }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let first = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { uploads.states[first] == .failed(.tooLarge) }
        let second = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { uploads.states[second] == .failed(.refused("No such agent")) }
    }

    @Test func notSubscribedRejoinsTheTopicAndRetriesOnce() async throws {
        let transport = FakeAttachmentTransport()
        transport.beginErrors.withLock { $0 = [ProtocolError(code: .notSubscribed, message: "Subscribe first")] }
        let topics = FakeTopics()
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport }, topic: SessionTopic(topics, session: session))
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { if case .ready? = uploads.states[token] { true } else { false } }
        #expect(topics.calls.contains(.rejoin(session)))
        #expect(transport.recorded.withLock { $0.begins.count } == 2)
        // The topic is left once nothing is uploading.
        await poll { topics.calls.last == .unfollow(session) }
    }

    @Test func anArbitraryTransportErrorIsAConnectionLossAndSendsNoCancel() async throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        struct Odd: Error {}
        let transport = FakeAttachmentTransport()
        transport.chunkError.withLock { $0 = Odd() }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let token = uploads.start(.file(try Self.file(10, in: dir)))
        await poll { uploads.states[token] == .failed(.connectionLost) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(transport.recorded.withLock { $0.cancels.isEmpty })
    }

    @Test func aFileThatShrinksMidUploadIsUnreadableAndTheDaemonIsToldToDropIt() async throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = FakeAttachmentTransport()
        transport.holdChunks.withLock { $0 = true }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let url = try Self.file(AttachmentLimits.chunkBytes + 10, in: dir)
        let token = uploads.start(.file(url))
        await poll { transport.recorded.withLock { !$0.begins.isEmpty } }
        // The first chunk is read and waits in the transport; the second read finds the file shorter.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 5)
        try handle.close()
        transport.holdChunks.withLock { $0 = false }
        await poll { uploads.states[token] == .failed(.unreadable) }
        await poll { transport.recorded.withLock { $0.cancels == [1] } }
    }

    @Test func aCancelledTaskLeavesNoStateAndTheTopicOnceItHasFinished() async throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = FakeAttachmentTransport()
        transport.holdChunks.withLock { $0 = true }
        let topics = FakeTopics()
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport }, topic: SessionTopic(topics, session: session))
        let token = uploads.start(.file(try Self.file(10, in: dir)))
        await poll { transport.recorded.withLock { !$0.begins.isEmpty } }
        uploads.cancel(token)
        // The task has fully finished once the topic is left (its last step).
        await poll { topics.calls.last == .unfollow(session) }
        #expect(uploads.states[token] == nil)
        #expect(uploads.source(of: token) == nil)
        await poll { transport.recorded.withLock { $0.cancels == [1] } }
    }

    @Test func theTopicIsLeftAfterAFailure() async throws {
        let topics = FakeTopics()
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        let transport = FakeAttachmentTransport()
        transport.beginErrors.withLock { $0 = [ProtocolError(code: .notFound, message: "gone")] }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport }, topic: SessionTopic(topics, session: session))
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { uploads.states[token] == .failed(.refused("gone")) }
        await poll { topics.calls.last == .unfollow(session) }
        #expect(topics.calls.first == .follow(session))
    }

    @Test func retryOnlyRestartsAFailedUpload() async throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = FakeAttachmentTransport()
        transport.holdChunks.withLock { $0 = true }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let token = uploads.start(.file(try Self.file(10, in: dir)))
        await poll { transport.recorded.withLock { !$0.begins.isEmpty } }
        uploads.retry(token) // still uploading
        transport.holdChunks.withLock { $0 = false }
        await poll { if case .ready? = uploads.states[token] { true } else { false } }
        uploads.retry(token) // ready
        try await Task.sleep(for: .milliseconds(20))
        #expect(transport.recorded.withLock { $0.begins.count } == 1)
    }

    @Test func readyUploadsAreReported() async throws {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        var reported: [AttachmentID] = []
        uploads.onReady = { reported.append($0.id) }
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { if case .ready? = uploads.states[token] { true } else { false } }
        #expect(reported == [AttachmentID(hashing: Data([1]))])
    }

    @Test func describeNamesTypesAndKinds() {
        let png = AttachmentUploads.describe(.file(URL(fileURLWithPath: "/x/shot.PNG")))
        #expect(png.name == "shot.PNG" && png.mimeType == "image/png" && png.kind == .image)
        let unknown = AttachmentUploads.describe(.file(URL(fileURLWithPath: "/x/blob")))
        #expect(unknown.mimeType == "application/octet-stream" && unknown.kind == .file)
        let data = AttachmentUploads.describe(.data(Data([1, 2]), name: "Pasted.png", mimeType: "image/png"))
        #expect(data.size == 2 && data.kind == .image)
    }
}
