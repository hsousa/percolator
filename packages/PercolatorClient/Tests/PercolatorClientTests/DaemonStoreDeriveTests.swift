import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #271: `DaemonStore.deriveAttachment` (topic held around the request on a remote store) and the project's image size.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreDeriveTests {
    nonisolated static let source = AttachmentID(hashing: Data("full".utf8))
    nonisolated static let small = AttachmentInfo(id: AttachmentID(hashing: Data("s".utf8)), name: "s.png", kind: .image, mimeType: "image/png", size: 3)

    private func store(_ link: ScriptedLink, joinsTopics: Bool) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: joinsTopics)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func aRemoteDeriveHoldsTheAgentsSessionTopic() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let agent = try #require(session.agents.first?.id)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            if case .attachmentDerive = request { return .attachment(Self.small) }
            return .accepted
        })
        let store = await store(link, joinsTopics: true)
        #expect(try await store.deriveAttachment(agent: agent, id: Self.source, imageSize: .small) == Self.small)
        let derive = Request.attachmentDerive(AttachmentDeriveParams(agentID: agent, id: Self.source, imageSize: .small))
        #expect(link.intents == [.sub(.session(session.id)), derive, .unsub(.session(session.id))])
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    @Test func refusalsAndWrongAnswersThrowAndReleaseTheTopic() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let agent = try #require(session.agents.first?.id)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            guard case .attachmentDerive(let params) = request else { return .accepted }
            return params.imageSize == .small ? .failure(ProtocolError(code: .attachmentNotFound, message: "No attachment x")) : .accepted
        })
        let store = await store(link, joinsTopics: true)
        await #expect(throws: ProtocolError.self) { _ = try await store.deriveAttachment(agent: agent, id: Self.source, imageSize: .small) }
        await #expect(throws: ClientError.unexpectedResponse) {
            _ = try await store.deriveAttachment(agent: agent, id: Self.source, imageSize: .medium)
        }
        #expect(store.topicHolds.isEmpty)
        await store.stop()
        // A dropped link: the request throws, the hold is released.
        await #expect(throws: (any Error).self) { _ = try await store.deriveAttachment(agent: agent, id: Self.source, imageSize: .small) }
        #expect(store.topicHolds.isEmpty)
    }

    @Test func aLocalStoreOrAnUnknownAgentSendsNoTopic() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { _ in .attachment(Self.small) })
        let store = await store(link, joinsTopics: false)
        let stranger = AgentID(host: Fixtures.host, local: "nobody")
        #expect(try await store.deriveAttachment(agent: stranger, id: Self.source, imageSize: .large) == Self.small)
        #expect(link.intents == [.attachmentDerive(AttachmentDeriveParams(agentID: stranger, id: Self.source, imageSize: .large))])
        await store.stop()
    }

    @Test func theProjectOfTheAgentDecidesItsSize() async throws {
        var project = Fixtures.project()
        project.settings = ProjectSettings(entries: [.imageSize: ProjectSettingEntry(user: .string("small"))])
        let session = Fixtures.session("main", in: project)
        let agent = try #require(session.agents.first?.id)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { _ in .accepted })
        let store = await store(link, joinsTopics: false)
        #expect(ImageSizePolicy.effective(client: .large, agent: agent, store: store) == .small)
        #expect(ImageSizePolicy.effective(client: .large, agent: AgentID(host: Fixtures.host, local: "x"), store: store) == .large)
        await store.stop()
    }
}
