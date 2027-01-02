import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1732 (ADR 0078): agents' project requests ride `Session.projectRequests`; the store lists them and sends the answer.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreProjectRequestsTests {
    nonisolated private static let host = HostID(rawValue: "test")

    nonisolated private static func request(_ id: String, at seconds: TimeInterval = 0) -> ProjectRequest {
        ProjectRequest(id: id, kind: .create, name: id, reason: "r", requestedAt: Date(timeIntervalSince1970: seconds))
    }

    nonisolated private static func session(_ local: String, _ requests: [ProjectRequest]?, status: SessionStatus = .idle) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: "p"), name: "name-\(local)", workspace: .root, status: status,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), projectRequests: requests)
    }

    private func connected(_ sessions: [Session], responder: @escaping @Sendable (Request) -> Response = { _ in .accepted }) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(sessions: sessions, seq: 5), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test func requestsFollowTheirSessions() async {
        let (store, link) = await connected([
            Self.session("s", [Self.request("late", at: 9)]), Self.session("t", [Self.request("early", at: 1)]),
            Self.session("u", [Self.request("archived")], status: .archived),
        ])
        #expect(store.projectRequests.map(\.id) == ["early", "late"])
        #expect(store.projectRequests.last?.sessionName == "name-s")
        var working = Self.request("late", at: 9)
        working.state = .working
        link.emit(6, .sessionUpserted(Self.session("s", [working])))
        await waitUntil { store.projectRequests.last?.request.state == .working }
        // Answered: only its agent is still to hear it.
        var answered = Self.request("early", at: 1)
        answered.state = .answered
        link.emit(7, .sessionUpserted(Self.session("t", [answered])))
        await waitUntil { store.projectRequests.map(\.id) == ["late"] }
        link.emit(8, .sessionUpserted(Self.session("s", [working], status: .archived)))
        await waitUntil { store.projectRequests.isEmpty }
        #expect(store.projectRequests.isEmpty)
        await store.stop()
    }

    /// A remote host's words are shown to be approved: nothing hidden in them.
    @Test func aRemoteRequestsTextIsCleaned() throws {
        var request = ProjectRequest(
            id: "r", kind: .folder, path: "/a\u{202E}b", url: "u\u{200B}", name: "n\u{200B}", parent: "/p\u{2066}", reason: "why\u{202E}",
            requestedAt: Date(timeIntervalSince1970: 0))
        request.failure = ProjectCloneFailure(kind: .other, message: "m\u{200B}")
        let clean = try #require(RemoteNames.clean(Self.session("s", [request])).projectRequests?.first)
        #expect(clean.path == "/ab" && clean.url == "u" && clean.name == "n" && clean.parent == "/p" && clean.reason == "why" && clean.failure?.message == "m")
    }

    @Test func theAnswerIsSentAsGivenAndARefusalThrown() async throws {
        let params = ProjectRequestAnswerParams(sessionID: SessionID(host: Self.host, local: "s"), requestID: "r", answer: .allow, name: "n", parent: "/p")
        let (store, link) = await connected([])
        try await store.answerProjectRequest(params)
        #expect(link.intents == [.sessionAnswerProjectRequest(params)])
        await store.stop()
        let (refusing, _) = await connected([]) { _ in .failure(ProtocolError(code: .gitIdentityMissing, message: "m")) }
        await #expect(throws: ProtocolError.self) { try await refusing.answerProjectRequest(params) }
        await refusing.stop()
    }
}
