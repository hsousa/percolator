import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Per-session models join their session's topic before they subscribe, re-join on `notSubscribed` and leave on stop
/// (#226), so a remote daemon admits their streams.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SessionTopicHoldTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let agent = AgentID(host: host, local: "a")
    static let notSubscribed = ProtocolError(code: .notSubscribed, message: "Subscribe to session:h:s first")

    private static let quick: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .milliseconds(5)) }

    /// Polls until `condition` holds or `timeout` passes (generous: only main-actor starvation under load makes it long);
    /// returns whether it held, so call sites `#require` it and a timeout reads as one.
    private func waitUntil(timeout: Duration = .seconds(30), _ condition: @MainActor () -> Bool) async -> Bool {
        let end = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < end { do { try await Task.sleep(for: .milliseconds(10)) } catch { break } }
        return condition()
    }

    private static func summary() -> DiffSummary {
        DiffSummary(sessionID: session, revision: 1, base: "HEAD", files: [], truncated: false)
    }

    // MARK: Diff

    @Test func diffJoinsBeforeItsFirstSubscribeAndLeavesOnStop() async throws {
        let source = FakeDiffSource()
        let (events, feed) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(), events))
        let topics = FakeTopics()
        topics.probe = { source.followCalls }
        let diff = DiffSession(session: Self.session, source: { source }, sleep: Self.quick, topic: SessionTopic(topics, session: Self.session))
        diff.start()
        try #require(await waitUntil { diff.phase == .live })
        #expect(topics.calls == [.follow(Self.session)])
        #expect(topics.probed == [0])
        feed.finish()
        await diff.stop()
        #expect(source.unsubscribes == 1)
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
    }

    @Test func diffRejoinsOnNotSubscribedAndRetriesUntilLive() async throws {
        let source = FakeDiffSource()
        let (events, feed) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.failure(Self.notSubscribed))
        source.enqueue(.stream(Self.summary(), events))
        let topics = FakeTopics()
        topics.probe = { source.followCalls }
        let diff = DiffSession(session: Self.session, source: { source }, sleep: Self.quick, topic: SessionTopic(topics, session: Self.session))
        diff.start()
        try #require(await waitUntil { diff.phase == .live })
        #expect(diff.phase == .live)
        #expect(source.followCalls == 2)
        // Joined once; the refusal re-joined (after the first subscribe, before the retry).
        #expect(topics.calls == [.follow(Self.session), .rejoin(Self.session)])
        #expect(topics.probed == [0, 1])
        feed.finish()
        await diff.stop()
    }

    @Test func diffStoppedWhileItsJoinIsPendingNeverSubscribesAndStillLeaves() async throws {
        let source = FakeDiffSource()
        let topics = FakeTopics()
        let hold = Hold()
        topics.holdNextFollow(hold)
        let diff = DiffSession(session: Self.session, source: { source }, sleep: Self.quick, topic: SessionTopic(topics, session: Self.session))
        diff.start()
        await hold.arrived()
        let stopping = Task { await diff.stop() }
        hold.release()
        await stopping.value
        #expect(source.followCalls == 0)
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
    }

    @Test func diffOfAnUnknownSessionIsUnavailableWithoutRejoiningAndLeavesOnStop() async throws {
        let source = FakeDiffSource()
        source.enqueue(.failure(ProtocolError(code: .notFound, message: "No such session")))
        let topics = FakeTopics()
        let diff = DiffSession(session: Self.session, source: { source }, sleep: Self.quick, topic: SessionTopic(topics, session: Self.session))
        diff.start()
        try #require(await waitUntil { diff.phase != .loading })
        #expect(diff.phase == .unavailable("No such session"))
        #expect(topics.calls == [.follow(Self.session)])
        await diff.stop()
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
    }

    @Test func diffWithoutATopicSubscribesAsBefore() async throws {
        let source = FakeDiffSource()
        let (events, feed) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(), events))
        let diff = DiffSession(session: Self.session, source: { source }, sleep: Self.quick)
        diff.start()
        try #require(await waitUntil { diff.phase == .live })
        #expect(diff.phase == .live)
        feed.finish()
        await diff.stop()
    }

    // MARK: Files

    @Test func filesRejoinsOnNotSubscribedAndGoesLive() async throws {
        let source = FakeFilesSource()
        source.setTree(["": []])
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.failure(Self.notSubscribed))
        source.enqueue(.stream(events))
        let topics = FakeTopics()
        topics.probe = { source.followCalls }
        let files = FilesSession(session: Self.session, source: { source }, sleep: Self.quick, topic: SessionTopic(topics, session: Self.session))
        files.start()
        try #require(await waitUntil { files.phase == .live })
        #expect(files.phase == .live)
        #expect(topics.calls == [.follow(Self.session), .rejoin(Self.session)])
        #expect(topics.probed == [0, 1])
        feed.finish()
        await files.stop()
        #expect(topics.calls.last == .unfollow(Self.session))
    }

    @Test func filesOfAnArchivedSessionStaysUnavailableAndKeepsItsTopicUntilStop() async throws {
        let source = FakeFilesSource()
        source.setTree(["": []])
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(events))
        source.enqueue(.failure(ProtocolError(code: .invalidRequest, message: "main is archived")))
        let topics = FakeTopics()
        let files = FilesSession(session: Self.session, source: { source }, sleep: Self.quick, topic: SessionTopic(topics, session: Self.session))
        files.start()
        try #require(await waitUntil { files.phase == .live })
        // Archived while followed: the stream ends, the next follow says `invalidRequest`.
        feed.finish()
        try #require(await waitUntil { files.phase == .unavailable("main is archived") })
        #expect(files.phase == .unavailable("main is archived"))
        #expect(topics.calls == [.follow(Self.session)])
        await files.stop()
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
    }

    // MARK: Agent

    @Test func agentJoinsItsResolvedSessionAndResolvesAgainAfterNotSubscribed() async throws {
        let source = FakeAgentSource()
        let (events, feed) = FakeAgentSource.makeStream()
        source.enqueue(.failure(Self.notSubscribed))
        source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Conversation(), seq: 0), events))
        let topics = FakeTopics()
        topics.probe = { source.follows }
        let agent = AgentSession(agent: Self.agent, source: { source }, sleep: Self.quick, topic: SessionTopic(topics) {
            // The mirror learns the agent's session only once the daemon has refused the first follow. Keyed on the
            // follow count, not on the test's timing: the retry's backoff is a few ms, so a test that sets this by
            // hand after seeing the first follow races the second one.
            source.follows >= 1 ? Self.session : nil
        })
        agent.start()
        try #require(await waitUntil { agent.phase == .live })
        #expect(agent.phase == .live)
        #expect(topics.calls == [.follow(Self.session)])
        #expect(topics.probed == [1])
        feed.finish()
        await agent.stop()
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
    }

    @Test func agentRejoinsAHeldTopicOnNotSubscribed() async throws {
        let source = FakeAgentSource()
        let (events, feed) = FakeAgentSource.makeStream()
        source.enqueue(.failure(Self.notSubscribed))
        source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Conversation(), seq: 0), events))
        let topics = FakeTopics()
        let agent = AgentSession(agent: Self.agent, source: { source }, sleep: Self.quick, topic: SessionTopic(topics, session: Self.session))
        agent.start()
        try #require(await waitUntil { agent.phase == .live })
        #expect(topics.calls == [.follow(Self.session), .rejoin(Self.session)])
        feed.finish()
        await agent.stop()
    }

    // MARK: Terminal

    @Test func terminalJoinsBeforeAttachingRejoinsOnNotSubscribedAndLeavesOnStop() async throws {
        let source = FakeTerminalSource()
        let (events, feed) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.failure(Self.notSubscribed))
        source.enqueue(.stream(events))
        let topics = FakeTopics()
        topics.probe = { source.attaches }
        let terminal = TerminalSession(
            terminal: FakeTerminalSource.terminal, source: { source }, sleep: Self.quick, topic: SessionTopic(topics, session: Self.session)
        )
        terminal.start()
        try #require(await waitUntil { terminal.phase == .live })
        #expect(terminal.phase == .live)
        #expect(topics.calls == [.follow(Self.session), .rejoin(Self.session)])
        #expect(topics.probed == [0, 1])
        feed.finish()
        await terminal.stop()
        #expect(topics.calls.last == .unfollow(Self.session))
    }
}
