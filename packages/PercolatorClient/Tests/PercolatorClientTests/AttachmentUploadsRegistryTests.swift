import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentUploadsRegistryTests {
    static let a = AgentID(host: HostID(rawValue: "t"), local: "a")
    static let b = AgentID(host: HostID(rawValue: "t"), local: "b")

    @Test func uploadsAreSharedPerAgentAndPrunedWithTheirAgents() {
        let registry = AttachmentUploadsRegistry { AttachmentUploads(agent: $0, transport: { nil }) }
        #expect(registry.uploads(for: Self.a) === registry.uploads(for: Self.a))
        let oldB = registry.uploads(for: Self.b)
        registry.retain([Self.a])
        #expect(registry.uploads(for: Self.b) !== oldB)
    }

    @Test func retainCancelsTheUploadsOfADroppedAgentAndLeavesItsTopic() async {
        let transport = FakeAttachmentTransport()
        transport.holdChunks.withLock { $0 = true }
        let topics = FakeTopics()
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        let registry = AttachmentUploadsRegistry { AttachmentUploads(agent: $0, transport: { transport }, topic: SessionTopic(topics, session: session)) }
        let uploads = registry.uploads(for: Self.b)
        let token = uploads.start(.data(Data([1, 2, 3]), name: "a", mimeType: "x/y"))
        await poll { transport.recorded.withLock { !$0.begins.isEmpty } }
        registry.retain([Self.a])
        await poll { transport.recorded.withLock { $0.cancels == [1] } }
        await poll { topics.calls.last == .unfollow(session) }
        #expect(uploads.states[token] == nil)
    }

    @Test func theStoreWiringJoinsTheAgentsSessionTopic() async {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: true)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        let agent = AgentID(host: Fixtures.host, local: "a-main")
        let uploads = AttachmentUploadsRegistry(store: store).uploads(for: agent)
        // The scripted link has no `DaemonClient`: the upload fails as a lost connection, after joining and leaving the topic.
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { uploads.states[token] == .failed(.connectionLost) }
        await poll { link.requests.contains(.unsub(.session(session.id))) }
        #expect(link.requests.contains(.sub(.session(session.id))))
        await store.stop()
    }

    @Test func anUploadBecomingReadyClearsAStaleMissingInThePreviews() async {
        let transport = FakeAttachmentTransport()
        let previews = AttachmentPreviews { agent, id in try await transport.readAttachment(agent: agent, id: id) }
        let registry = AttachmentUploadsRegistry(previews: previews) { AttachmentUploads(agent: $0, transport: { transport }) }
        let id = AttachmentID(hashing: Data([1]))
        #expect(await previews.outcome(agent: Self.a, id: id) == .missing)
        let uploads = registry.uploads(for: Self.a)
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await poll { if case .ready? = uploads.states[token] { true } else { false } }
        #expect(previews.cached(agent: Self.a, id: id) == nil)
    }

    @Test func theTopicIsHeldUntilTheCancelIsAnswered() async throws {
        let transport = FakeAttachmentTransport()
        transport.holdChunks.withLock { $0 = true }
        let topics = FakeTopics()
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        let uploads = AttachmentUploads(agent: Self.a, transport: { transport }, topic: SessionTopic(topics, session: session))
        let token = uploads.start(.data(Data([1, 2]), name: "a", mimeType: "x/y"))
        await poll { transport.recorded.withLock { !$0.begins.isEmpty } }
        transport.holdCancels.withLock { $0 = true }
        uploads.cancel(token)
        try await Task.sleep(for: .milliseconds(40)) // the upload task has ended; the cancel is still unanswered
        #expect(topics.calls == [.follow(session)])
        transport.holdCancels.withLock { $0 = false }
        await poll { topics.calls.last == .unfollow(session) }
        #expect(transport.recorded.withLock { $0.cancels } == [1])
    }

    @Test func aCancelBeforeBeginSendsNoBegin() async throws {
        let transport = FakeAttachmentTransport()
        let topics = FakeTopics()
        let hold = Hold()
        topics.holdNextFollow(hold)
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        let uploads = AttachmentUploads(agent: Self.a, transport: { transport }, topic: SessionTopic(topics, session: session))
        let token = uploads.start(.data(Data([1]), name: "a", mimeType: "x/y"))
        await hold.arrived() // parked joining the topic, before `begin`
        uploads.cancel(token)
        hold.release()
        await poll { topics.calls.last == .unfollow(session) }
        #expect(transport.recorded.withLock { $0.begins.isEmpty && $0.cancels.isEmpty })
    }
}
