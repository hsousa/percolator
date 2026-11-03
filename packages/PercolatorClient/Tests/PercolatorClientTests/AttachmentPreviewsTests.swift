import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentPreviewsTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
    static let other = AgentID(host: HostID(rawValue: "t"), local: "b")
    static let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)

    static func data(_ id: AttachmentID, bytes: Int = 0) -> AttachmentData {
        AttachmentData(info: AttachmentInfo(id: id, name: "", kind: .image, mimeType: "", size: Int64(bytes)), data: Data(count: bytes))
    }

    static func ids(_ count: Int) -> [AttachmentID] { (0..<count).map { AttachmentID(hashing: Data([UInt8($0)])) } }

    @Test func concurrentLookupsShareOneFetchAndTheAnswerIsCached() async {
        final class Count { var value = 0 }
        let fetches = Count()
        let previews = AttachmentPreviews { _, _ in fetches.value += 1; return AttachmentData(info: Self.info, data: Data([1])) }
        async let first = previews.outcome(agent: Self.agent, id: Self.info.id)
        async let second = previews.outcome(agent: Self.agent, id: Self.info.id)
        let expected = AttachmentPreviews.Outcome.data(AttachmentData(info: Self.info, data: Data([1])))
        #expect(await [first, second] == [expected, expected])
        #expect(fetches.value == 1)
        #expect(previews.cached(agent: Self.agent, id: Self.info.id) != nil)
    }

    /// Each read joins the agent's session topic before asking and leaves once answered (a remote daemon refuses a read
    /// without it); a `notSubscribed` answer re-sends `sub` and asks once more.
    @Test func aReadHoldsTheSessionTopicAroundTheFetch() async {
        let topics = FakeTopics()
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        final class Answers { var list: [any Error] = [ProtocolError(code: .notSubscribed, message: "x")] }
        let answers = Answers()
        let previews = AttachmentPreviews(
            topic: { _ in SessionTopic(topics, session: session) },
            fetch: { _, _ in
                #expect(topics.calls.last == .follow(session) || topics.calls.last == .rejoin(session), "fetched outside the topic")
                if !answers.list.isEmpty { throw answers.list.removeFirst() }
                return AttachmentData(info: Self.info, data: Data([1]))
            }
        )
        #expect(await previews.outcome(agent: Self.agent, id: Self.info.id) == .data(AttachmentData(info: Self.info, data: Data([1]))))
        #expect(topics.calls == [.follow(session), .rejoin(session), .unfollow(session)])
        // A cached answer asks nothing.
        _ = await previews.outcome(agent: Self.agent, id: Self.info.id)
        #expect(topics.calls.count == 3)
        // A refused read leaves too.
        answers.list = [ProtocolError(code: .attachmentNotFound, message: "x")]
        #expect(await previews.outcome(agent: Self.agent, id: Self.ids(1)[0]) == .missing)
        #expect(topics.calls.suffix(2) == [.follow(session), .unfollow(session)])
    }

    @Test func refusalsMapToOutcomesAndOnlyConnectionLossIsRetried() async {
        final class Answers { var list: [any Error] = [ProtocolError(code: .attachmentNotFound, message: "x"), ProtocolError(code: .attachmentTooLarge, message: "x"), ClientError.connectionClosed] }
        let answers = Answers()
        let previews = AttachmentPreviews { _, _ in throw answers.list.removeFirst() }
        let ids = Self.ids(3)
        #expect(await previews.outcome(agent: Self.agent, id: ids[0]) == .missing)
        #expect(await previews.outcome(agent: Self.agent, id: ids[1]) == .tooLarge)
        #expect(await previews.outcome(agent: Self.agent, id: ids[2]) == .unavailable)
        #expect(previews.cached(agent: Self.agent, id: ids[0]) == .missing)
        #expect(previews.cached(agent: Self.agent, id: ids[2]) == nil)
    }

    @Test func theCacheIsBoundedByCount() async {
        let previews = AttachmentPreviews(capacity: 2) { _, id in Self.data(id) }
        let ids = Self.ids(3)
        for id in ids { _ = await previews.outcome(agent: Self.agent, id: id) }
        #expect(previews.cached(agent: Self.agent, id: ids[0]) == nil)
        #expect(previews.cached(agent: Self.agent, id: ids[2]) != nil)
    }

    @Test func aHitRefreshesTheEntrySoItIsEvictedLast() async {
        let previews = AttachmentPreviews(capacity: 2) { _, id in Self.data(id) }
        let ids = Self.ids(3)
        _ = await previews.outcome(agent: Self.agent, id: ids[0])
        _ = await previews.outcome(agent: Self.agent, id: ids[1])
        _ = await previews.outcome(agent: Self.agent, id: ids[0]) // hit: 0 is now newest
        _ = await previews.outcome(agent: Self.agent, id: ids[2])
        #expect(previews.cached(agent: Self.agent, id: ids[0]) != nil)
        #expect(previews.cached(agent: Self.agent, id: ids[1]) == nil)
    }

    @Test func theCacheIsBoundedByBytesAndOneHugeAnswerIsNotKept() async {
        let previews = AttachmentPreviews(capacity: 10, byteBudget: 100) { _, id in Self.data(id, bytes: id == Self.ids(4)[3] ? 500 : 60) }
        let ids = Self.ids(4)
        _ = await previews.outcome(agent: Self.agent, id: ids[0])
        _ = await previews.outcome(agent: Self.agent, id: ids[1]) // 120 > 100: the oldest goes
        #expect(previews.cached(agent: Self.agent, id: ids[0]) == nil)
        #expect(previews.cached(agent: Self.agent, id: ids[1]) != nil)
        let huge = await previews.outcome(agent: Self.agent, id: ids[3])
        if case .data(let answer) = huge { #expect(answer.data.count == 500) } else { Issue.record("not data") }
        #expect(previews.cached(agent: Self.agent, id: ids[3]) == nil)
        #expect(previews.cached(agent: Self.agent, id: ids[1]) != nil)
    }

    @Test func answersAreKeptPerAgent() async {
        let previews = AttachmentPreviews { agent, id in
            if agent == Self.other { throw ProtocolError(code: .attachmentNotFound, message: "x") }
            return Self.data(id)
        }
        let id = Self.ids(1)[0]
        #expect(await previews.outcome(agent: Self.other, id: id) == .missing)
        #expect(previews.cached(agent: Self.agent, id: id) == nil)
        if case .data = await previews.outcome(agent: Self.agent, id: id) {} else { Issue.record("not data") }
    }

    @Test func aStoredUploadDropsAStaleMissingAndFetchesAgain() async {
        let transport = FakeAttachmentTransport()
        let previews = AttachmentPreviews { agent, id in try await transport.readAttachment(agent: agent, id: id) }
        let id = Self.info.id
        #expect(await previews.outcome(agent: Self.agent, id: id) == .missing)
        _ = await previews.outcome(agent: Self.agent, id: id)
        #expect(transport.recorded.withLock { $0.reads.count } == 1) // cached
        transport.readResults.withLock { $0[id] = .success(AttachmentData(info: Self.info, data: Data([1]))) }
        previews.noteStored(id, agent: Self.agent)
        #expect(previews.cached(agent: Self.agent, id: id) == nil)
        if case .data = await previews.outcome(agent: Self.agent, id: id) {} else { Issue.record("not data") }
    }

    @Test func aStoredUploadKeepsDataEntries() async {
        let previews = AttachmentPreviews { _, id in Self.data(id) }
        let id = Self.ids(1)[0]
        _ = await previews.outcome(agent: Self.agent, id: id)
        previews.noteStored(id, agent: Self.agent)
        #expect(previews.cached(agent: Self.agent, id: id) != nil)
    }

    @Test func aStoredUploadKeepsAnotherAgentsMissing() async {
        let previews = AttachmentPreviews { _, _ in throw ProtocolError(code: .attachmentNotFound, message: "x") }
        let id = Self.ids(1)[0]
        _ = await previews.outcome(agent: Self.other, id: id)
        previews.noteStored(id, agent: Self.agent)
        #expect(previews.cached(agent: Self.other, id: id) == .missing)
    }
}
